# Compatibility for existing consumers. New packages should request the
# individual GStreamer packages directly through callPackage.
{
  config,
  lib,
  newScope,
  pkgs,
}:

let
  packages = {
    inherit (pkgs)
      gstreamer
      gstreamermm
      gst-plugins-base
      gst-plugins-good
      gst-plugins-bad
      gst-plugins-ugly
      gst-plugins-rs
      gst-rtsp-server
      gst-libav
      gst-devtools
      gst-editing-services
      icamerasrc-ipu6
      icamerasrc-ipu6ep
      icamerasrc-ipu6epmtl
      icamerasrc-ipu7x
      icamerasrc-ipu75xa
      ;
  };

  # Only scoped overrides need to rebind dependencies. For example, an
  # override of Base must also reach Good through its package arguments.
  legacy = lib.makeScope newScope (
    self:
    let
      scope = self // {
        apple-sdk = self.apple-sdk_gstreamer;
      };
      rebind = _: package: package.override (args: builtins.intersectAttrs args scope);
    in
    lib.mapAttrs rebind packages
    // {
      apple-sdk_gstreamer = pkgs.apple-sdk;
    }
    // lib.optionalAttrs config.allowAliases {
      gst-plugins-viperfx = throw "'gst_all_1.gst-plugins-viperfx' was removed as it is broken and not maintained upstream"; # Added 2024-12-16
      gst-vaapi = throw "'gst_all_1.gst-vaapi' has been removed in GStreamer 1.28. Users are recommended to switch to gst-plugins-bad, however it is not an in-place upgrade."; # Added 2026-06-28
    }
  );
in
legacy // packages
