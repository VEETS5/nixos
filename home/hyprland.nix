{ config, lib, pkgs, osConfig, ... }:
let
  noctalia = "${config.programs.noctalia.package}/bin/noctalia";
  hostname = osConfig.networking.hostName;
  isDesktop = hostname == "nixtop";

  # Retries up to 15s until XWayland reports the MSI MAG 272Q X50 as primary
  # (`+*DP-n`). Uses absolute store paths so it never depends on Hyprland's PATH.
  setXwaylandPrimary = pkgs.writeShellScript "set-xwayland-primary" ''
    for _ in $(${pkgs.coreutils}/bin/seq 1 15); do
      out=$(${osConfig.programs.hyprland.package}/bin/hyprctl monitors 2>/dev/null \
        | ${pkgs.gawk}/bin/awk '/^Monitor /{m=$2} /MAG 272Q X50/{print m; exit}')
      if [ -n "$out" ]; then
        ${pkgs.xrandr}/bin/xrandr --output "$out" --primary 2>/dev/null || true
        if ${pkgs.xrandr}/bin/xrandr --listmonitors 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q "+\\*$out"; then
          exit 0
        fi
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
  '';

  # Returns 0 when it is safe to turn monitors off via DPMS, or 1 while a game
  # (GameMode active) or any visible fullscreen window (games, fullscreen video)
  # is running. Lets hypridle ignore stuck desktop D-Bus Video Wake Locks
  # without ever blanking mid-game when playing on a controller.
  canDpmsOff = pkgs.writeShellScript "can-dpms-off" ''
    if [ -x /run/wrappers/bin/gamemoded ] && /run/wrappers/bin/gamemoded -s 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q "gamemode is active"; then
      exit 1
    fi
    active_ws=$(${osConfig.programs.hyprland.package}/bin/hyprctl monitors -j 2>/dev/null       | ${pkgs.jq}/bin/jq -c '[.[].activeWorkspace.id]' 2>/dev/null || echo '[]')
    if ${osConfig.programs.hyprland.package}/bin/hyprctl workspaces -j 2>/dev/null       | ${pkgs.jq}/bin/jq -e --argjson active "$active_ws"         'any(.[]; (.id as $id | $active | index($id)) and .hasfullscreen)' >/dev/null 2>&1; then
      exit 1
    fi
    exit 0
  '';
in
{
  # Noctalia manages the wallpaper (and triggers Stylix rebuilds on change);
  # disable Stylix's automatic hyprpaper target so they don't compete.
  stylix.targets.hyprland.hyprpaper.enable = false;

  wayland.windowManager.hyprland = {
    enable = true;
    # Installed system-wide by programs.hyprland in configuration.nix.
    package = null;
    portalPackage = null;
    configType = "lua";
    # AMD RDNA4 (gfx1201) DMA-BUF modifiers fail PipeWire negotiation with
    # Chromium/Electron WebRTC (Vesktop/Discord), immediately tearing down the
    # stream. Force SHM so screen sharing works reliably, and allow restore tokens.
    xdph.settings.screencopy = {
      force_shm = true;
      allow_token_by_default = true;
    };
    systemd = {
      enable = true;
      variables = [
        "DISPLAY"
        "HYPRLAND_INSTANCE_SIGNATURE"
        "WAYLAND_DISPLAY"
        "XDG_CURRENT_DESKTOP"
        "XDG_SESSION_DESKTOP"
        "XDG_SESSION_TYPE"
      ];
      extraCommands = [
        # Clear any stale NIRI_SOCKET (e.g. after switching from Niri without
        # rebooting — otherwise Noctalia picks it before Hyprland IPC) and
        # reset any unit that hit start-limit-hit at the greeter.
        "systemctl --user unset-environment NIRI_SOCKET"
        "systemctl --user reset-failed"
        "systemctl --user stop hyprland-session.target"
        "systemctl --user start hyprland-session.target"
      ];
    };

    # Deep-merges with Stylix's colors (active/inactive border, shadow, background).
    settings.config = {
      general = {
        gaps_in = 5;
        gaps_out = 5;
        border_size = 2;
        layout = "dwindle";
      };

      decoration = {
        rounding = 8;
        rounding_power = 2;
        shadow = {
          enabled = true;
          range = 4;
          render_power = 3;
        };
        blur = {
          enabled = true;
          size = 3;
          passes = 1;
          vibrancy = 0.1696;
        };
      };

      animations.enabled = true;

      dwindle = {
        preserve_split = true;
      };

      scrolling = {
        column_width = 0.5;
        explicit_column_widths = "0.33333, 0.5, 0.66667";
        fullscreen_on_one_column = true;
      };

      input = {
        kb_layout = "us";
        repeat_delay = 300;
        repeat_rate = 50;
        follow_mouse = 1;
        # Desktop uses flat accel at -0.75 (0.25x): 3200 DPI -> 800 eDPI across all mice.
        sensitivity = if isDesktop then -0.75 else 0.2;
        touchpad = {
          tap_to_click = true;
          tap_and_drag = true;
          drag_lock = true;
        };
      } // lib.optionalAttrs isDesktop {
        # Flat (1:1 linear) pointer profile for all desktop mice — disables
        # libinput's default adaptive acceleration consistently across mice.
        accel_profile = "flat";
      };

      binds = {
        scroll_event_delay = 150;
      };

      misc = {
        disable_hyprland_logo = true;
        disable_splash_rendering = true;
        force_default_wallpaper = 0;
        # FreeSync / Adaptive Sync in fullscreen apps only (no desktop flicker).
        vrr = if isDesktop then 2 else 0;
        # Only wake displays on keyboard press (not mouse move) so wireless
        # mouse / desk micro-jitter never wakes the OLED from DPMS standby.
        mouse_move_enables_dpms = false;
        key_press_enables_dpms = true;
        # Honor wlr-foreign-toplevel activate requests (Noctalia's Alt+Tab switcher
        # & taskbar) so picking a window actually focuses it across monitors/workspaces.
        focus_on_activate = true;
        # Unfullscreen the current window if you Alt+Tab / focus another window.
        on_focus_under_fullscreen = 2;
        # Hide parent foot terminal while a GUI child app is open.
        enable_swallow = true;
        swallow_regex = "^(foot)$";
        swallow_exception_regex = "^(wev|foot)$";
      };

      layers = {
        # Let Noctalia's Alt+Tab switcher / launcher appear above fullscreen games.
        allow_new_top_layers_over_existing_fullscreen = true;
      };

      render = {
        # Bypass compositor copies for fullscreen games on desktop.
        direct_scanout = if isDesktop then 2 else 0;
      };
    };

    extraConfig = ''
      -- Cursor
      hl.env("XCURSOR_THEME", "${config.stylix.cursor.name}")
      hl.env("XCURSOR_SIZE", "${toString config.stylix.cursor.size}")
      hl.env("HYPRCURSOR_SIZE", "${toString config.stylix.cursor.size}")

      -- Monitors
      ${if isDesktop then ''
      -- Matched by make/model/serial, not connector: DP-n names swap between boots.
      local leftMonitor  = "desc:Microstep MAG 272Q X50 0x01010101"
      local rightMonitor = "desc:Dell Inc. DELL P2425E DHL8204"
      hl.monitor({
        output = leftMonitor,
        mode = "2560x1440@500",
        position = "0x0",
        scale = 1,
      })
      hl.monitor({
        output = rightMonitor,
        mode = "1920x1200@99.997",
        position = "2560x0",
        scale = 1,
      })

      -- Pin independent workspace sets to each monitor (1..9 left, 11..19 right).
      for i = 1, 9 do
        hl.workspace_rule({ workspace = tostring(i),      monitor = leftMonitor,  default = (i == 1) })
        hl.workspace_rule({ workspace = tostring(10 + i), monitor = rightMonitor, default = (i == 1) })
      end
      '' else ''
      hl.monitor({
        output = "eDP-1",
        mode = "2880x1800@120",
        position = "auto",
        scale = "auto",
      })
      ''}
      hl.monitor({
        output = "",
        mode = "preferred",
        position = "auto",
        scale = "auto",
      })

      -- Touchpad gestures (3-finger horizontal swipe to switch workspaces)
      hl.gesture({
        fingers = 3,
        direction = "horizontal",
        action = "workspace",
      })

      -- Animations
      hl.curve("easeOutQuint",   { type = "bezier", points = { {0.23, 1},    {0.32, 1}    } })
      hl.curve("linear",         { type = "bezier", points = { {0, 0},       {1, 1}       } })
      hl.curve("almostLinear",   { type = "bezier", points = { {0.5, 0.5},   {0.75, 1}    } })
      hl.curve("quick",          { type = "bezier", points = { {0.15, 0},    {0.1, 1}     } })
      hl.curve("easy",           { type = "spring", mass = 1, stiffness = 238.1191, damping = 24.21279333 })

      hl.animation({ leaf = "global",        enabled = true, speed = 10,   bezier = "default" })
      hl.animation({ leaf = "border",        enabled = true, speed = 5.39, bezier = "easeOutQuint" })
      hl.animation({ leaf = "windows",       enabled = true, speed = 4.79, spring = "easy" })
      hl.animation({ leaf = "windowsIn",     enabled = true, speed = 4.1,  spring = "easy",   style = "popin 87%" })
      hl.animation({ leaf = "windowsOut",    enabled = true, speed = 1.49, bezier = "linear", style = "popin 87%" })
      hl.animation({ leaf = "fadeIn",        enabled = true, speed = 1.73, bezier = "almostLinear" })
      hl.animation({ leaf = "fadeOut",       enabled = true, speed = 1.46, bezier = "almostLinear" })
      hl.animation({ leaf = "fade",          enabled = true, speed = 3.03, bezier = "quick" })
      hl.animation({ leaf = "layers",        enabled = true, speed = 3.81, bezier = "easeOutQuint" })
      hl.animation({ leaf = "layersIn",      enabled = true, speed = 4,    bezier = "easeOutQuint", style = "fade" })
      hl.animation({ leaf = "layersOut",     enabled = true, speed = 1.5,  bezier = "linear",       style = "fade" })
      hl.animation({ leaf = "fadeLayersIn",  enabled = true, speed = 1.79, bezier = "almostLinear" })
      hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.39, bezier = "almostLinear" })
      hl.animation({ leaf = "workspaces",    enabled = true, speed = 1.94, bezier = "almostLinear", style = "fade" })
      hl.animation({ leaf = "workspacesIn",  enabled = true, speed = 1.21, bezier = "almostLinear", style = "fade" })
      hl.animation({ leaf = "workspacesOut", enabled = true, speed = 1.94, bezier = "almostLinear", style = "fade" })

      -- Keybindings (carried over from Niri)
      local mainMod = "SUPER"

      -- Apps & window actions
      hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd("foot"))
      hl.bind(mainMod .. " + space",  hl.dsp.exec_cmd("${noctalia} msg panel-toggle launcher"))
      hl.bind(mainMod .. " + Q",      hl.dsp.window.close())
      hl.bind(mainMod .. " + W",      hl.dsp.exec_cmd("firefox"))
      hl.bind(mainMod .. " + E",      hl.dsp.exec_cmd("dolphin"))
      hl.bind(mainMod .. " + P",      hl.dsp.exec_cmd("spotify"))
      hl.bind(mainMod .. " + S",      hl.dsp.exec_cmd("steam"))
      hl.bind(mainMod .. " + V",      hl.dsp.exec_cmd("vesktop"))
      hl.bind(mainMod .. " + C",      hl.dsp.exec_cmd("t3code-desktop"))

      ${if isDesktop then ''
      -- Directional monitor helpers: silent no-op when there is no monitor in that direction.
      local function adjacent_monitor(dir)
        local active = hl.get_active_monitor()
        if not active then return nil end
        local best, best_dist = nil, math.huge
        for _, m in ipairs(hl.get_monitors()) do
          if m.id ~= active.id then
            local dx = m.x - active.x
            if (dir == "left" and dx < 0) or (dir == "right" and dx > 0) then
              local dist = math.abs(dx)
              if dist < best_dist then
                best, best_dist = m, dist
              end
            end
          end
        end
        return best
      end

      local function focus_monitor(dir)
        local target = adjacent_monitor(dir)
        if target then
          hl.dispatch(hl.dsp.focus({ monitor = target.name }))
        end
      end

      local function move_window_to_monitor(dir)
        local target = adjacent_monitor(dir)
        if target and target.active_workspace and hl.get_active_window() then
          hl.dispatch(hl.dsp.window.move({ workspace = target.active_workspace.id }))
        end
      end
      '' else ""}

      -- Focus navigation
      hl.bind(mainMod .. " + H", hl.dsp.focus({ direction = "left" }))
      hl.bind(mainMod .. " + L", hl.dsp.focus({ direction = "right" }))
      ${if isDesktop then ''
      hl.bind(mainMod .. " + J", function() focus_monitor("left") end)
      hl.bind(mainMod .. " + K", function() focus_monitor("right") end)
      '' else ''
      hl.bind(mainMod .. " + J", hl.dsp.focus({ direction = "down" }))
      hl.bind(mainMod .. " + K", hl.dsp.focus({ direction = "up" }))
      ''}

      -- Move windows
      hl.bind(mainMod .. " + SHIFT + H", hl.dsp.window.move({ direction = "left" }))
      hl.bind(mainMod .. " + SHIFT + L", hl.dsp.window.move({ direction = "right" }))
      ${if isDesktop then ''
      hl.bind(mainMod .. " + SHIFT + J", function() move_window_to_monitor("left") end)
      hl.bind(mainMod .. " + SHIFT + K", function() move_window_to_monitor("right") end)
      '' else ''
      hl.bind(mainMod .. " + SHIFT + J", hl.dsp.window.move({ direction = "down" }))
      hl.bind(mainMod .. " + SHIFT + K", hl.dsp.window.move({ direction = "up" }))
      ''}

      -- Arrow-key directional focus & move (extra convenience, especially for vertical stacks on desktop)
      hl.bind(mainMod .. " + left",          hl.dsp.focus({ direction = "left" }))
      hl.bind(mainMod .. " + right",         hl.dsp.focus({ direction = "right" }))
      hl.bind(mainMod .. " + up",            hl.dsp.focus({ direction = "up" }))
      hl.bind(mainMod .. " + down",          hl.dsp.focus({ direction = "down" }))
      hl.bind(mainMod .. " + SHIFT + left",  hl.dsp.window.move({ direction = "left" }))
      hl.bind(mainMod .. " + SHIFT + right", hl.dsp.window.move({ direction = "right" }))
      hl.bind(mainMod .. " + SHIFT + up",    hl.dsp.window.move({ direction = "up" }))
      hl.bind(mainMod .. " + SHIFT + down",  hl.dsp.window.move({ direction = "down" }))

      -- Per-monitor workspaces: each monitor gets its own 1..9 range (sorted left-to-right:
      -- 1..9 on monitor 1, 11..19 on monitor 2, etc.) so Mod+N never jumps monitors.
      local function monitor_workspace_id(num)
        local active = hl.get_active_monitor()
        if not active then return num end
        local mons = hl.get_monitors()
        table.sort(mons, function(a, b)
          if a.x ~= b.x then return a.x < b.x end
          return a.id < b.id
        end)
        for idx, m in ipairs(mons) do
          if m.id == active.id then
            return (idx - 1) * 10 + num
          end
        end
        return num
      end

      for i = 1, 9 do
        hl.bind(mainMod .. " + " .. i, function()
          hl.dispatch(hl.dsp.focus({ workspace = monitor_workspace_id(i) }))
        end)
        hl.bind(mainMod .. " + SHIFT + " .. i, function()
          hl.dispatch(hl.dsp.window.move({ workspace = monitor_workspace_id(i) }))
        end)
      end

      -- Scratchpad (special overlay workspace on Super+` / Super+Shift+`)
      hl.bind(mainMod .. " + grave",         hl.dsp.workspace.toggle_special("scratchpad"))
      hl.bind(mainMod .. " + SHIFT + grave", hl.dsp.window.move({ workspace = "special:scratchpad" }))

      -- Alt+Tab visual window switcher (Noctalia overlay; hold Alt, tap Tab, release to focus)
      hl.bind("ALT + Tab",         hl.dsp.exec_cmd("${noctalia} msg window-switcher hold"))
      hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("${noctalia} msg window-switcher hold reverse"))

      -- Layout mode: T = tiling (dwindle), A = scrolling (native Hyprland scrolling layout)
      hl.bind(mainMod .. " + T", function()
        hl.config({ general = { layout = "dwindle" } })
      end)
      hl.bind(mainMod .. " + A", function()
        hl.config({ general = { layout = "scrolling" } })
      end)

      -- Sizing & fullscreen
      hl.bind(mainMod .. " + R", function()
        if hl.get_config("general.layout") == "scrolling" then
          hl.dispatch(hl.dsp.layout("colresize +conf"))
        else
          hl.dispatch(hl.dsp.layout("togglesplit"))
        end
      end)
      hl.bind(mainMod .. " + F",         hl.dsp.window.fullscreen({ mode = "maximized" }))
      hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
      hl.bind(mainMod .. " + minus", function()
        if hl.get_config("general.layout") == "scrolling" then
          hl.dispatch(hl.dsp.layout("colresize -0.1"))
        else
          hl.dispatch(hl.dsp.window.resize({ x = -100, y = 0, relative = true }))
        end
      end, { repeating = true })
      hl.bind(mainMod .. " + equal", function()
        if hl.get_config("general.layout") == "scrolling" then
          hl.dispatch(hl.dsp.layout("colresize +0.1"))
        else
          hl.dispatch(hl.dsp.window.resize({ x = 100, y = 0, relative = true }))
        end
      end, { repeating = true })

      -- Screenshots
      hl.bind("Print", hl.dsp.exec_cmd("sh -c 'grim - | satty -f - --output-filename ~/Pictures/screenshot-$(date +%s).png --copy-command wl-copy'"))
      hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd("sh -c 'grim -g \"$(slurp)\" - | satty -f - --output-filename ~/Pictures/screenshot-$(date +%s).png --copy-command wl-copy'"))

      -- Media & brightness
      hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+"),  { locked = true, repeating = true })
      hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),  { locked = true, repeating = true })
      hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
      hl.bind("XF86AudioPlay",         hl.dsp.exec_cmd("playerctl play-pause"),                       { locked = true })
      hl.bind("XF86AudioNext",         hl.dsp.exec_cmd("playerctl next"),                             { locked = true })
      hl.bind("XF86AudioPrev",         hl.dsp.exec_cmd("playerctl previous"),                         { locked = true })
      hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set 5%+"),                      { locked = true, repeating = true })
      hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),                      { locked = true, repeating = true })

      -- Mouse bindings
      hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ direction = "right" }))
      hl.bind(mainMod .. " + mouse_up",   hl.dsp.focus({ direction = "left" }))
      hl.bind(mainMod .. " + mouse:272",  hl.dsp.window.drag(),   { mouse = true })
      hl.bind(mainMod .. " + mouse:273",  hl.dsp.window.resize(), { mouse = true })

      -- Noctalia shell controls
      hl.bind(mainMod .. " + backslash",     hl.dsp.exec_cmd("${noctalia} msg bar-toggle"))
      hl.bind(mainMod .. " + comma",         hl.dsp.exec_cmd("${noctalia} msg settings-toggle"))
      hl.bind(mainMod .. " + SHIFT + comma", hl.dsp.exec_cmd("${noctalia} msg panel-toggle control-center"))

      -- Exit session
      hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exit())

      -- Window rules
      hl.window_rule({
        name = "noctalia-float",
        match = { class = "^dev\\.noctalia\\.Noctalia$" },
        float = true,
      })

      -- Steam's toasts ("friend is now playing ...") are separate windows; float
      -- them in the bottom-right without grabbing focus.
      hl.window_rule({
        name = "steam-notification-toasts",
        match = { class = "^steam$", title = "^notificationtoasts" },
        float = true,
        no_initial_focus = true,
        move = "monitor_w-window_w-16 monitor_h-window_h-16",
      })

      hl.window_rule({
        name = "steam-games",
        match = { class = "^steam_app_" },
        fullscreen = true,
      })

      hl.window_rule({
        name = "gamescope",
        match = { class = "^\\.?gamescope(-wrapped)?$" },
        fullscreen = true,
      })

      -- OLED pixel refresh (home/oled-refresh.nix): always fullscreen.
      hl.window_rule({
        name = "oled-refresh",
        match = { class = "^com\\.vito\\.oled-refresh$" },
        fullscreen = true,
      })

      -- Keep clipboard history hidden from screen shares / recordings.
      hl.window_rule({
        name = "copyq-no-screenshare",
        match = { class = "^com\\.github\\.hluk\\.copyq$" },
        no_screen_share = true,
      })

      -- Firefox Picture-in-Picture: float and pin across all workspaces.
      hl.window_rule({
        name = "firefox-pip",
        match = { title = "^Picture-in-Picture$" },
        float = true,
        pin = true,
      })

      -- Satty screenshot editor: float and center at ~75% of the monitor so the
      -- full image and toolbar (Copy/Save) stay visible without going fullscreen
      -- or being squished by existing tiled windows.
      hl.window_rule({
        name = "satty-float",
        match = { class = "^com\\.gabm\\.satty$" },
        float = true,
        center = true,
        size = "monitor_w*0.75 monitor_h*0.78",
      })

      -- Startup services
      hl.on("hyprland.start", function()
        hl.exec_cmd("copyq --start-server")
        -- Runs headless if no tray host is present — still serves as the bluez
        -- pairing agent and drives auto-reconnect for known devices.
        hl.exec_cmd("${pkgs.blueman}/bin/blueman-applet")
      end)
      ${if isDesktop then ''
      -- Keep the 2560x1440@500 MSI MAG 272Q X50 as the XWayland/XRandR primary output
      -- (looked up by model so DP-n renumbering across boots never breaks it),
      -- otherwise Proton/XWayland games cap their resolution list to the Dell.
      -- Uses a 1s delay so XWayland finishes registering the output after boot,
      -- config reloads (`nrd`), or MSI DisplayPort sleep/wake reconnects.
      local function set_xwayland_primary()
        hl.exec_cmd("${setXwaylandPrimary}")
      end

      hl.on("hyprland.start", set_xwayland_primary)
      hl.on("config.reloaded", set_xwayland_primary)
      hl.on("monitor.added", set_xwayland_primary)
      hl.on("monitor.layout_changed", set_xwayland_primary)

      -- Bind virtual touchscreen / tablet input (Sunshine libvirtualhid) to the
      -- streamed MSI monitor rather than [[Auto]] (which defaults to the
      -- focused monitor or Monitor ID 0, i.e. the Dell).
      local function bind_touch_to_primary()
        for _, m in ipairs(hl.get_monitors()) do
          if m.description and m.description:find("MAG 272Q X50", 1, true) then
            hl.config({
              input = {
                touchdevice = { output = m.name },
                tablet = { output = m.name },
              },
            })
            return
          end
        end
      end

      hl.on("hyprland.start", bind_touch_to_primary)
      hl.on("config.reloaded", bind_touch_to_primary)
      hl.on("monitor.added", bind_touch_to_primary)
      hl.on("monitor.layout_changed", bind_touch_to_primary)
      '' else ""}
    '';
  };

  # Ensure XWayland primary monitor is set once graphical-session.target is up
  # (after DISPLAY=:0 has been imported into the systemd user environment).
  systemd.user.services.xwayland-primary = lib.mkIf isDesktop {
    Unit = {
      Description = "Set MSI MAG 272Q X50 as XWayland primary monitor";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${setXwaylandPrimary}";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Wake Hyprland DPMS as soon as a Moonlight/VoidLink client touches Sunshine's
  # HTTP/HTTPS ports (Sunshine probes KMS before running global_prep_cmd).
  systemd.user.services.sunshine-dpms-wake = lib.mkIf isDesktop {
    Unit = {
      Description = "Wake Hyprland DPMS on incoming Sunshine connections";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      Conflicts = [ "sunshine-dpms-wake-live.service" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${pkgs.python3}/bin/python3 ${config.home.homeDirectory}/.config/sunshine/dpms-wake-watcher.py";
      Restart = "always";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # OLED burn-in protection (desktop + laptop): turn displays off via DPMS after
  # 5 minutes idle (no auto-suspend so remote Tailscale / T3 Code stays online).
  # Ignore D-Bus/systemd idle inhibits so stuck Electron/browser Video Wake Locks
  # cannot keep the OLED on for hours, and omit on-resume so phantom mouse jitter
  # cannot wake DPMS (Hyprland wakes on keypress via key_press_enables_dpms).
  services.hypridle = {
    enable = true;
    settings = {
      general = {
        ignore_dbus_inhibit = true;
        ignore_systemd_inhibit = true;
      };
      listener = [
        {
          timeout = 300;
          condition_cmd = "${canDpmsOff}";
          condition_retry = 60;
          on-timeout = "${osConfig.programs.hyprland.package}/bin/hyprctl dispatch 'hl.dsp.dpms({ action = \"disable\" })'";
        }
      ];
    };
  };

  systemd.user.services.hypridle = lib.mkIf isDesktop {
    Unit.Conflicts = [ "oled-idle-live.service" ];
  };
}
