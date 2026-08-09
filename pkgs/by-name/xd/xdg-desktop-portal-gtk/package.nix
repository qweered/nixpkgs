{
  stdenv,
  lib,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  xdg-desktop-portal,
  gtk3,
  gnome-desktop,
  glib,
  wrapGAppsHook3,
  gsettings-desktop-schemas,
  withWallpaperPreview ? true,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "xdg-desktop-portal-gtk";
  version = "1.15.3";

  src = fetchFromGitHub {
    owner = "flatpak";
    repo = "xdg-desktop-portal-gtk";
    rev = finalAttrs.version;
    sha256 = "sha256-aeSm6Wd0EMaZb7tYpnKT/QBt9l/fVyQLgvn5aBqQOAc=";
  };

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
    wrapGAppsHook3
  ];

  buildInputs = [
    glib
    gtk3
    xdg-desktop-portal
    gsettings-desktop-schemas # settings exposed by settings portal
  ]
  ++ lib.optionals withWallpaperPreview [
    # Only the wallpaper preview uses this, through libgnome-desktop-3. Building
    # the GTK 4 libraries as well would drag gtk4 and gst-plugins-bad into the
    # closure for no gain.
    (gnome-desktop.override { withGtk4 = false; })
  ];

  # These are all `auto` upstream, so a dependency going missing would silently
  # drop a portal instead of failing the build.
  mesonFlags = [
    (lib.mesonEnable "wallpaper" withWallpaperPreview)
    (lib.mesonEnable "settings" true)
    (lib.mesonEnable "appchooser" true)
    (lib.mesonEnable "lockdown" true)
  ];

  meta = {
    description = "Desktop integration portals for sandboxed apps";
    homepage = "https://github.com/flatpak/xdg-desktop-portal-gtk";
    maintainers = with lib.maintainers; [ jtojnar ];
    platforms = lib.platforms.linux;
    license = lib.licenses.lgpl21Plus;
  };
})
