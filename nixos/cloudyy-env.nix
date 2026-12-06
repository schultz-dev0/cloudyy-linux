# Cloudyy's runtime environment: the cloudyy-* command wrappers and the GI/QML/GSettings paths that
# they, Quickshell and the Hyprland session need. System-wide via modules/desktop.nix; the Home Manager
# services in home/desktop.nix reuse the paths.
pkgs:
let
  inherit (pkgs) lib;
  repo = "/home/schultz/cloudyy-linux";
  typelibPath = lib.makeSearchPath "lib/girepository-1.0" [
    pkgs.gtk4 pkgs.libadwaita pkgs.glib.out pkgs.pango.out pkgs.gdk-pixbuf
    pkgs.harfbuzz pkgs.graphene pkgs.gobject-introspection
  ];
  qmlPath = "${pkgs.qt6.qt5compat}/${pkgs.qt6.qtbase.qtQmlPrefix}";
  schemaPath = "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}/glib-2.0/schemas";
  commands = builtins.filter (lib.hasPrefix "cloudyy") (builtins.attrNames (builtins.readDir ../bin));
in
{
  inherit repo typelibPath qmlPath schemaPath;
  # Compositor-managed launches need real profile commands, not only shell PATH edits.
  wrappers = map (name: pkgs.writeShellScriptBin name ''
    export PATH="${repo}/bin:$PATH"
    export GI_TYPELIB_PATH="${typelibPath}"
    export QML_IMPORT_PATH="${qmlPath}"
    export GSETTINGS_SCHEMA_DIR="${schemaPath}"
    exec "${repo}/bin/${name}" "$@"
  '') commands;
}
