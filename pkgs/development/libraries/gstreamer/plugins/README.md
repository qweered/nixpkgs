# Selecting GStreamer elements

Use the same `gst-elements` interface on every platform supported by GStreamer.
Linux extracts individual plugins and selects separate library outputs.
Other systems use the standard collections, so selecting one element can
retain its entire collection.
Base and Ugly support Unix. Good and Bad support Linux and Darwin.

Selectors reflect the host platform. For example, `v4l2src` is available on
Linux and `avfvideosrc` on macOS. Bindings can use `gst-elements.lib-video`
on both without choosing a platform-specific package.

Use the factory names from the application's pipelines. For example, a GTK
application with the GApps wrapper hook can use these inputs.

```nix
buildInputs = [ gstreamer ] ++ (with gst-elements; [
  filesrc
  decodebin
  jpegdec
  videoconvert
  gtksink
]);
```

The GStreamer setup hook sets `GST_PLUGIN_SYSTEM_PATH_1_0`. Preserve it in the
application wrapper. Use qualified names like `gst-elements.zbar` if a local
variable shadows the factory name.

* A plugin is one shared object. `jpegdec` and `jpegenc` share an output.
  Core factories such as `filesrc` select GStreamer itself.
* Modules without factories in the build sandbox have a `plugin-<name>`
  selector. Examples include `plugin-typefindfunctions` and `plugin-va`.
  Hardware-dependent factories may appear only on the target machine.
* Bindings that load shared libraries by path can use `lib-<name>`.
  For example, GtkD loads `${gst-elements.lib-app}/lib/libgstapp-1.0.so.0`.
  This leaves the choice of pipeline plugins to the application. These
  outputs contain runtime libraries. Select the library explicitly for
  introspection too. For example, Keysign imports GstVideo and therefore
  includes `lib-video`. Use the standard collection for headers and
  pkg-config files when compiling against its API.
* Known supporting plugins propagate through `buildInputs`. For example,
  `decodebin` brings in type detection. The application still chooses its
  decoders and camera backends. Test representative pipelines at runtime.
  GNOME Keysign tests both its scanner and the implicit conversion pipeline.
* Applications accepting arbitrary pipelines can still request the original
  collections. Library-only users can depend on the collection that provides
  the API. Base and Bad put shared libraries in the standard `lib` output.
  Existing `gst_all_1` consumers remain supported.

## Packaging and updates

Each Linux collection build produces a development output, shared data, a
bundle of plugin files and one output per runtime library. Translations and
other data can be shared without retaining unrelated plugins. `split.sh`
resolves linked libraries, rewrites ELF search paths and relocates typelibs.
`runtime.nix` lists supporting plugins loaded dynamically.

Selecting a factory builds a small derivation that copies its module from
the bundle. All users of that module share the same derivation. A symlink
would retain the entire bundle in the runtime closure. Building from a cold
cache can still require downloading the bundle. The catalog check extracts
all modules in one job, compares the inventory and rejects references to
the bundles or development outputs.

Nix needs library output names before compiling the collections. Regenerate
the module list from the original packages first, review optional features
in `build.nix`, then regenerate the factory map on native x86_64-linux.

```sh
dir=pkgs/development/libraries/gstreamer/plugins
modules=$(nix-build -A gst-element-map.modules --no-out-link) &&
  install -m644 "$modules" "$dir/modules.json"
index=$(nix-build -A gst-element-map --no-out-link) &&
  install -m644 "$index" "$dir/elements.json"
nix-build -A gstreamer.tests.elements --no-out-link
nix-build -A gnome-keysign --no-out-link
```

Review both generated files. The selector set filters modules disabled by the
host package's Meson flags. Check `collections.nix` for differences in module
names and factories only available on Darwin. The Linux tests compare the
split inventory with the original collections and check runtime closures.
Other hosts test the selectors against their installed GStreamer registry.

Qt 5 has a separate target because its setup hooks conflict with Qt 6.
`faac` requires permission to use unfree FAAC. `rpicamsrc` is ARM32-only.
ONNX is deferred. Other upstream features without working dependencies in
this checkout include libvisual, sidplay, avtp, dts, iqa, lcevcencoder,
musepack, nvcomp, nvdswrapper, openni2, svthevcenc, svtjpegxs, tflite,
wpe and wpe2.
