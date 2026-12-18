{ ... }:
{
  # Satty embeds `.root { min-width: 65rem; }` (~953px at 11pt), which overflows
  # narrower windows (e.g. a 706px half-screen tile on nixpad) and clips the
  # right side of the toolbar (Copy/Save) and screenshot. Remove that floor and
  # tighten toolbar padding so the entire UI stays visible even when resized
  # smaller or tiled.
  xdg.configFile."satty/overrides.css".text = ''
    .root {
        min-width: 0;
        min-height: 0;
    }

    .toolbar {
        padding: 2px 4px;
    }

    .toolbar button {
        min-width: 24px;
        min-height: 24px;
        padding: 3px 5px;
    }

    .toolbar spinbutton {
        min-height: 24px;
    }

    .toolbar spinbutton text {
        min-width: 36px;
    }

    .toolbar separator {
        margin: 2px;
    }
  '';
}
