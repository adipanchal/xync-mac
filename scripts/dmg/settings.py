# dmgbuild settings for the Xync installer (used by scripts/make-dmg.sh).
# The layout matches scripts/dmg/background.swift: a 660×440 background, the app on the left,
# Applications on the right, the arrow between them.
import os.path

application = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
appname = os.path.basename(application)

format = "ULFO"  # LZFSE, macOS 10.11+
filesystem = "APFS"
size = None
files = [application]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(application, "Contents", "Resources", "AppIcon.icns")  # the volume's icon

background = defines["background"]  # noqa: F821
# Finder starts the background ~20 pt below the window's top edge, under its title bar
window_rect = ((200, 120), (660, 460))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False

icon_size = 128
text_size = 13
label_pos = "bottom"
arrange_by = None
# Leave the app untouched. Hiding the extension sets FinderInfo and breaks strict code signing checks.
icon_locations = {
    appname: (170, 236),
    "Applications": (490, 236),
}
