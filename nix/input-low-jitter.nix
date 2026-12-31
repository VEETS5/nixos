# Mouse-agnostic input latency & jitter optimization for nixtop (500 Hz desktop).
#
# Modeled on the host-side checks and fixes from InputLab (USB power management,
# PCIe ASPM, CPU deep idle stalls, interrupt core isolation, and flat pointer
# delivery), implemented cleanly at the controller/kernel level so it applies
# identically to any mouse on any port (Pulsar X2H, Finalmouse ULX, etc.).
{ pkgs, ... }:
let
  irqAffinityScript = pkgs.writeShellScript "nixtop-irq-affinity" ''
    set -euo pipefail

    pin_pci_device() {
      local pci_dir="$1"
      local cpu="$2"
      local label="$3"
      local pinned=""

      if [ -d "$pci_dir/msi_irqs" ]; then
        for irq in $(${pkgs.coreutils}/bin/ls "$pci_dir/msi_irqs" 2>/dev/null | ${pkgs.coreutils}/bin/sort -n); do
          if [ -w "/proc/irq/$irq/smp_affinity_list" ]; then
            if echo "$cpu" > "/proc/irq/$irq/smp_affinity_list" 2>/dev/null; then
              pinned="''${pinned:+$pinned,}$irq"
            fi
          fi
        done
      elif [ -r "$pci_dir/irq" ]; then
        local irq
        irq=$(cat "$pci_dir/irq")
        if [ -n "$irq" ] && [ "$irq" != "0" ] && [ -w "/proc/irq/$irq/smp_affinity_list" ]; then
          if echo "$cpu" > "/proc/irq/$irq/smp_affinity_list" 2>/dev/null; then
            pinned="$irq"
          fi
        fi
      fi

      if [ -n "$pinned" ]; then
        echo "Pinned $label ($(basename "$pci_dir")) IRQs [$pinned] -> CPU $cpu"
      fi
    }

    # Isolate high-rate GPU and NIC interrupts on dedicated physical cores
    # (Ryzen 7 9800X3D: physical cores 0..7 are CPUs 0..7, SMT siblings 8..15).
    # Core 0 stays free for kernel housekeeping.
    for dev in /sys/bus/pci/devices/*; do
      [ -r "$dev/vendor" ] && [ -r "$dev/device" ] || continue
      vendor=$(cat "$dev/vendor")
      device=$(cat "$dev/device")
      drv=$(basename "$(readlink -f "$dev/driver" 2>/dev/null)" 2>/dev/null || true)

      # Discrete RX 9070 XT (500 Hz display/GPU interrupts) -> Core 1 (CPU 1)
      # Integrated Radeon 610M iGPU -> Core 1 sibling (CPU 9) so it never
      # collides with USB xHCI cores.
      if [ "$vendor" = "0x1002" ] && [ "$device" = "0x7550" ]; then
        pin_pci_device "$dev" 1 "amdgpu-dgpu"
      elif [ "$drv" = "amdgpu" ]; then
        pin_pci_device "$dev" 9 "amdgpu-igpu"
      fi

      # Wired Ethernet NIC (RTL8126 5GbE) -> Core 2
      if [ "$drv" = "r8169" ]; then
        pin_pci_device "$dev" 2 "ethernet"
      fi
    done

    # Dynamically isolate every USB xHCI controller (PCI class 0x0c0330) onto
    # its own CPU so mice/dongles never contend with GPU, NIC, or each other.
    # CPU-direct AMD xHCI controllers get first pick of primary cores 4, 5, 6;
    # chipset (xhci-pci-prom21) and external (ASMedia) controllers get 3, 7, 15.
    cpu_direct_pool=(4 5 6 12 13 14)
    other_xhci_pool=(3 7 15 14 13 12)
    cd_idx=0
    ot_idx=0

    for dev in $(${pkgs.coreutils}/bin/ls -d /sys/bus/pci/devices/* | ${pkgs.coreutils}/bin/sort); do
      [ -r "$dev/class" ] || continue
      cls=$(cat "$dev/class")
      [ "$cls" = "0x0c0330" ] || continue

      vendor=$(cat "$dev/vendor" 2>/dev/null || true)
      drv=$(basename "$(readlink -f "$dev/driver" 2>/dev/null)" 2>/dev/null || true)

      # Ensure xHCI PCI runtime PM stays awake immediately on switch and resume.
      if [ -w "$dev/power/control" ]; then
        echo on > "$dev/power/control" 2>/dev/null || true
      fi

      if [ "$drv" = "xhci_hcd" ] && [ "$vendor" = "0x1022" ]; then
        cpu="''${cpu_direct_pool[$((cd_idx % ''${#cpu_direct_pool[@]}))]}"
        cd_idx=$((cd_idx + 1))
        pin_pci_device "$dev" "$cpu" "xhci-cpu-direct"
      else
        cpu="''${other_xhci_pool[$((ot_idx % ''${#other_xhci_pool[@]}))]}"
        ot_idx=$((ot_idx + 1))
        pin_pci_device "$dev" "$cpu" "xhci-$drv"
      fi
    done
  '';

  # Grant logged-in user WebHID/USB access to Pulsar mice/dongles (VID 3554) so
  # bbb.pulsar.gg works in Chromium without root. Must be <73 (before
  # 73-seat-late.rules applies TAG+="uaccess").
  pulsarWebHidRules = pkgs.writeTextFile {
    name = "70-pulsar-udev-rules";
    destination = "/etc/udev/rules.d/70-pulsar.rules";
    text = ''
      SUBSYSTEM=="usb", ATTR{idVendor}=="3554", MODE="0660", TAG+="uaccess"
      SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", MODE="0660", TAG+="uaccess"
    '';
  };

  # Mouse-agnostic Linux polling & jitter diagnostic CLI (reads raw evdev
  # timestamps directly; no root required when in the `input` group).
  mouseJitter = pkgs.writeScriptBin "mouse-jitter" ''
    #!${pkgs.python3}/bin/python3
    import argparse
    import glob
    import math
    import os
    import select
    import statistics
    import struct
    import subprocess
    import sys
    import time

    # struct input_event on 64-bit Linux: long tv_sec, long tv_usec, u16 type, u16 code, s32 value
    EVENT_FMT = "llHHi"
    EVENT_SIZE = struct.calcsize(EVENT_FMT)
    EV_SYN = 0x00
    SYN_REPORT = 0x00
    EV_REL = 0x02
    REL_X = 0x00
    REL_Y = 0x01


    def read_text(path, default=""):
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                return f.read().strip()
        except OSError:
            return default


    def parse_interrupts():
        irq_info = {}
        try:
            with open("/proc/interrupts", "r", encoding="utf-8") as f:
                lines = f.readlines()
        except OSError:
            return irq_info
        if not lines:
            return irq_info
        ncpu = len(lines[0].split())
        for line in lines[1:]:
            parts = line.split()
            if not parts or not parts[0].endswith(":"):
                continue
            irq = parts[0][:-1]
            if not irq.isdigit():
                continue
            counts = [int(x) for x in parts[1 : 1 + ncpu] if x.isdigit()]
            total = sum(counts)
            eff = read_text(f"/proc/irq/{irq}/effective_affinity_list", "?")
            smp = read_text(f"/proc/irq/{irq}/smp_affinity_list", "?")
            desc = " ".join(parts[1 + ncpu :])
            irq_info[irq] = {"total": total, "eff": eff, "smp": smp, "desc": desc}
        return irq_info


    def usb_topology():
        bus_to_pci = {}
        for bus_path in sorted(glob.glob("/sys/bus/usb/devices/usb*")):
            bus = os.path.basename(bus_path)
            pci = os.path.basename(os.path.realpath(os.path.join(bus_path, "..")))
            bus_to_pci[bus] = pci

        pci_devices = {}
        for pci_path in sorted(glob.glob("/sys/bus/pci/devices/*")):
            cls = read_text(os.path.join(pci_path, "class"))
            if cls != "0x0c0330":
                continue
            pci = os.path.basename(pci_path)
            drv = os.path.basename(os.path.realpath(os.path.join(pci_path, "driver"))) if os.path.exists(os.path.join(pci_path, "driver")) else "?"
            ven = read_text(os.path.join(pci_path, "vendor"))
            dev = read_text(os.path.join(pci_path, "device"))
            pwr = read_text(os.path.join(pci_path, "power/control"), "?")
            l0s = read_text(os.path.join(pci_path, "link/l0s_aspm"), "-")
            l1 = read_text(os.path.join(pci_path, "link/l1_aspm"), "-")
            irqs = sorted(os.listdir(os.path.join(pci_path, "msi_irqs")), key=int) if os.path.isdir(os.path.join(pci_path, "msi_irqs")) else []
            kind = "CPU-direct" if (drv == "xhci_hcd" and ven == "0x1022") else ("Chipset" if "prom" in drv else "ASMedia/Ext")
            pci_devices[pci] = {
                "pci": pci,
                "drv": drv,
                "id": f"{ven}:{dev}",
                "kind": kind,
                "power": pwr,
                "aspm": f"{l0s}/{l1}",
                "irqs": irqs,
                "devices": [],
            }

        for dev_path in sorted(glob.glob("/sys/bus/usb/devices/[0-9]*")):
            name = os.path.basename(dev_path)
            if ":" in name:
                continue
            if not os.path.exists(os.path.join(dev_path, "idVendor")):
                continue
            bus_num = name.split("-")[0]
            pci = bus_to_pci.get(f"usb{bus_num}")
            if pci in pci_devices:
                prod = read_text(os.path.join(dev_path, "product")) or "(unnamed)"
                mfg = read_text(os.path.join(dev_path, "manufacturer"))
                spd = read_text(os.path.join(dev_path, "speed"), "?")
                pwr = read_text(os.path.join(dev_path, "power/control"), "?")
                label = f"{mfg} {prod}".strip()
                pci_devices[pci]["devices"].append(f"{name} {label} ({spd}M, power={pwr})")

        return pci_devices


    def print_status():
        print("=== nixtop Input & Jitter Health ===")
        cmdline = read_text("/proc/cmdline")
        print(f"Kernel:            {os.uname().release}")
        print(f"USB autosuspend:   {read_text('/sys/module/usbcore/parameters/autosuspend', '?')}  (want -1)")
        print(f"usbhid.mousepoll:  {read_text('/sys/module/usbhid/parameters/mousepoll', '?')}  (0 = native device rate)")
        print(f"PCIe ASPM policy:  {read_text('/sys/module/pcie_aspm/parameters/policy', '?')}")
        print(f"CPU governor/EPP:  {read_text('/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor', '?')} / {read_text('/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference', '?')}")
        print(f"timer_migration:   {read_text('/proc/sys/kernel/timer_migration', '?')}  (want 0)")

        states = []
        for s in sorted(glob.glob("/sys/devices/system/cpu/cpu0/cpuidle/state*")):
            dis = read_text(os.path.join(s, "disable"), "0")
            if dis == "0":
                states.append(f"{read_text(os.path.join(s, 'name'))}({read_text(os.path.join(s, 'latency'))}us)")
        print(f"Active C-states:   {', '.join(states) if states else 'none'}")

        flags = [k for k in ("preempt=full", "processor.max_cstate=", "pcie_aspm.policy=", "usbcore.autosuspend=") if k in cmdline]
        print(f"Cmdline flags:     {', '.join(flags) if flags else '(none yet — reboot after switch)'}")

        try:
            out = subprocess.check_output(["hyprctl", "getoption", "input:accel_profile"], text=True, stderr=subprocess.DEVNULL)
            accel = out.splitlines()[0].strip() if out else "?"
            print(f"Hyprland accel:    {accel}")
        except Exception:
            pass

        irqs = parse_interrupts()
        gpu_cpus = set()
        nic_cpus = set()
        for irq, info in irqs.items():
            if "amdgpu" in info["desc"] and info["total"] > 0:
                gpu_cpus.add(info["eff"])
            if "eth0" in info["desc"] or "enp" in info["desc"]:
                nic_cpus.add(info["eff"])

        print(f"\nGPU active CPUs:   {', '.join(sorted(gpu_cpus)) or '?'}")
        print(f"NIC active CPUs:   {', '.join(sorted(nic_cpus)) or '?'}")

        print("\n=== USB xHCI Controllers ===")
        for pci, info in usb_topology().items():
            active = [f"irq {i}@CPU{irqs[i]['eff']}(smp={irqs[i]['smp']})" for i in info["irqs"] if i in irqs]
            warn = []
            for i in info["irqs"]:
                if i in irqs:
                    if irqs[i]["eff"] in gpu_cpus:
                        warn.append("COLLIDES WITH GPU")
                    if irqs[i]["eff"] in nic_cpus:
                        warn.append("COLLIDES WITH NIC")
            warn_s = f"  [! {', '.join(sorted(set(warn)))}]" if warn else ""
            print(f"  {pci} [{info['kind']:11s}] pwr={info['power']:4s} aspm={info['aspm']}  {', '.join(active)}{warn_s}")
            for d in info["devices"]:
                print(f"      -> {d}")


    def find_mouse_event_devices():
        devs = []
        for path in sorted(glob.glob("/dev/input/event*")):
            ev_name = os.path.basename(path)
            sys_ev = f"/sys/class/input/{ev_name}/device"
            rel_caps = read_text(os.path.join(sys_ev, "capabilities/rel"))
            if not rel_caps:
                continue
            try:
                mask = int(rel_caps.split()[-1], 16)
            except ValueError:
                continue
            # Require REL_X (bit 0) and REL_Y (bit 1)
            if (mask & 0x3) != 0x3:
                continue
            name = read_text(os.path.join(sys_ev, "name"), ev_name)
            if "libvirtualhid" in name.lower():
                continue
            devs.append((path, name, os.path.realpath(sys_ev)))
        return devs


    def controller_for_input(sys_real):
        cur = sys_real
        usb_dev = None
        pci_dev = None
        while cur and cur != "/":
            base = os.path.basename(cur)
            if usb_dev is None and os.path.exists(os.path.join(cur, "idVendor")):
                usb_dev = base
            if os.path.exists(os.path.join(cur, "class")) and read_text(os.path.join(cur, "class")) == "0x0c0330":
                pci_dev = base
                break
            cur = os.path.dirname(cur)
        return usb_dev, pci_dev


    def run_capture(seconds):
        devs = find_mouse_event_devices()
        if not devs:
            print("No readable pointer event devices found.", file=sys.stderr)
            sys.exit(1)

        fds = {}
        for path, name, sys_real in devs:
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
                fds[fd] = (path, name, sys_real)
            except OSError:
                continue

        if not fds:
            print("Could not open any /dev/input/event* devices (check `input` group).", file=sys.stderr)
            sys.exit(1)

        print(f"Move any mouse continuously in smooth circles to start ({seconds:.0f}s capture)...")
        active_fd = None
        try:
            while active_fd is None:
                rlist, _, _ = select.select(list(fds.keys()), [], [], 0.25)
                for fd in rlist:
                    data = os.read(fd, EVENT_SIZE * 64)
                    for off in range(0, len(data) - (len(data) % EVENT_SIZE), EVENT_SIZE):
                        _, _, etype, ecode, eval_ = struct.unpack_from(EVENT_FMT, data, off)
                        if etype == EV_REL and ecode in (REL_X, REL_Y) and abs(eval_) >= 2:
                            active_fd = fd
                            break
                    if active_fd is not None:
                        break

            path, name, sys_real = fds[active_fd]
            usb_dev, pci_dev = controller_for_input(sys_real)
            topo = usb_topology()
            ctrl_note = ""
            if pci_dev and pci_dev in topo:
                c = topo[pci_dev]
                ctrl_note = f" | USB {usb_dev} on {pci_dev} ({c['kind']})"
            print(f"Locked onto: {name} ({path}){ctrl_note}")
            print("Keep moving smoothly...")

            # Close unused fds
            for fd in list(fds.keys()):
                if fd != active_fd:
                    os.close(fd)

            timestamps = []
            rel_moved = False
            start = time.monotonic()
            deadline = start + seconds

            while time.monotonic() < deadline:
                rlist, _, _ = select.select([active_fd], [], [], 0.05)
                if not rlist:
                    continue
                try:
                    data = os.read(active_fd, EVENT_SIZE * 256)
                except BlockingIOError:
                    continue
                for off in range(0, len(data) - (len(data) % EVENT_SIZE), EVENT_SIZE):
                    sec, usec, etype, ecode, eval_ = struct.unpack_from(EVENT_FMT, data, off)
                    if etype == EV_REL and ecode in (REL_X, REL_Y) and eval_ != 0:
                        rel_moved = True
                    elif etype == EV_SYN and ecode == SYN_REPORT and rel_moved:
                        timestamps.append(sec * 1_000_000 + usec)
                        rel_moved = False
        finally:
            if active_fd is not None:
                os.close(active_fd)
            else:
                for fd in fds:
                    os.close(fd)

        if len(timestamps) < 50:
            print(f"Too few motion reports captured ({len(timestamps)}). Move continuously during the test.")
            sys.exit(1)

        # Compute inter-report deltas in microseconds; exclude deliberate pauses (>25 ms)
        raw_dt = [b - a for a, b in zip(timestamps, timestamps[1:]) if b > a]
        dt = [x for x in raw_dt if x <= 25_000]
        if len(dt) < 50:
            print("Not enough continuous motion samples.")
            sys.exit(1)

        dt_sorted = sorted(dt)
        med = statistics.median(dt_sorted)
        # Snap nominal rate to standard USB polling tiers
        tiers = [125, 250, 500, 1000, 2000, 4000, 8000]
        est_hz = 1_000_000.0 / med if med > 0 else 0
        nominal_hz = min(tiers, key=lambda h: abs(h - est_hz))
        nominal_us = 1_000_000.0 / nominal_hz

        def pct(p):
            idx = min(len(dt_sorted) - 1, max(0, int(math.ceil(p / 100.0 * len(dt_sorted))) - 1))
            return dt_sorted[idx]

        mean_us = statistics.mean(dt_sorted)
        stdev_us = statistics.stdev(dt_sorted)
        jitter_mad = statistics.median([abs(x - med) for x in dt_sorted])
        coalesced = sum(1 for x in dt_sorted if x >= nominal_us * 1.5)
        bunched = sum(1 for x in dt_sorted if x <= nominal_us * 0.5)
        coal_pct = 100.0 * coalesced / len(dt_sorted)
        bunch_pct = 100.0 * bunched / len(dt_sorted)

        print(f"\n=== Results ({len(dt_sorted)} intervals) ===")
        print(f"Nominal / Avg Hz:  {nominal_hz} Hz  (avg {1_000_000.0 / mean_us:.1f} Hz, nominal slot {nominal_us / 1000.0:.3f} ms)")
        print(f"Median / Mean:     {med / 1000.0:.3f} ms / {mean_us / 1000.0:.3f} ms")
        print(f"Jitter (MAD / SD): {jitter_mad / 1000.0:.3f} ms / {stdev_us / 1000.0:.3f} ms")
        print(f"Percentiles:       p95={pct(95)/1000.0:.3f} ms  p99={pct(99)/1000.0:.3f} ms  p99.9={pct(99.9)/1000.0:.3f} ms  max={dt_sorted[-1]/1000.0:.3f} ms")
        print(f"Coalesced (>=1.5x):{coalesced:5d} ({coal_pct:.2f}%)  [2x-gap / missed-poll indicator]")
        print(f"Bunched  (<=0.5x): {bunched:5d} ({bunch_pct:.2f}%)  [burst-delivery indicator]")

        if pci_dev and pci_dev in topo and topo[pci_dev]["kind"] != "CPU-direct":
            print(f"\nTip: This mouse is on {pci_dev} ({topo[pci_dev]['kind']}).")
            print("     For lowest USB jitter on MSI PRO X870E-P WIFI, plug mouse receivers into")
            print("     the rear CPU-direct ports (Black USB 2.0 x2, Red 10Gbps x2, or Blue 5Gbps near Flash BIOS).")


    def main():
        ap = argparse.ArgumentParser(description="Mouse-agnostic Linux USB/IRQ health & evdev jitter tester")
        ap.add_argument("--status", action="store_true", help="Print USB/IRQ/power/Hyprland health only")
        ap.add_argument("-s", "--seconds", type=float, default=5.0, help="Capture duration in seconds (default: 5)")
        args = ap.parse_args()

        print_status()
        if not args.status:
            print()
            run_capture(args.seconds)


    if __name__ == "__main__":
        main()
  '';
in
{
  # ── Kernel latency & power-management parameters (desktop only) ────────────
  # - usbcore.autosuspend=-1: disables USB selective suspend globally across all
  #   mice, wireless receivers, hubs, and shared devices (BT/audio).
  # - pcie_aspm.policy=performance: disables PCIe L0s/L1 link sleep on xHCI host
  #   controllers without breaking S3/S4 hibernation (unlike pcie_aspm=off).
  # - processor.max_cstate=2: eliminates ACPI C3 (350 us wake latency) while
  #   preserving C2 (18 us) for 9800X3D Precision Boost headroom and S3/S4 sleep.
  # - preempt=full: switches dynamic preemption from PREEMPT_LAZY to full
  #   preemption so high-rate input and 500 Hz compositor threads aren't tick-delayed.
  # Note: usbhid.mousepoll is deliberately left at 0 so 1K, 2K, 4K, and 8K mice
  # all use their native USB endpoint bInterval without clamping or distortion.
  boot.kernelParams = [
    "usbcore.autosuspend=-1"
    "pcie_aspm.policy=performance"
    "processor.max_cstate=2"
    "preempt=full"
  ];

  # Keep kernel timers on the CPU that queued them instead of migrating into
  # IRQ-dedicated cores.
  boot.kernel.sysctl."kernel.timer_migration" = 0;

  # ── Mouse-agnostic USB & xHCI runtime PM udev rules ────────────────────────
  # Keep every xHCI PCI controller (CPU-direct, chipset, ASMedia) and every USB
  # root hub/device awake while running — never bound to a single mouse VID/PID.
  services.udev.packages = [ pulsarWebHidRules ];
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="pci", ATTR{class}=="0x0c0330", TEST=="power/control", ATTR{power/control}="on"
    ACTION=="add|change", SUBSYSTEM=="usb", TEST=="power/control", ATTR{power/control}="on"
  '';

  # ── Dynamic USB xHCI / GPU / NIC IRQ core isolation ────────────────────────
  systemd.services.nixtop-irq-affinity = {
    description = "Isolate USB xHCI, GPU, and NIC interrupts onto dedicated CPU cores";
    after = [ "systemd-udev-settle.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${irqAffinityScript}";
    };
  };

  # Re-apply IRQ pinning after S3 suspend / S4 hibernate resume.
  powerManagement.resumeCommands = ''
    ${irqAffinityScript} || true
  '';

  environment.systemPackages = [ mouseJitter ];
}
