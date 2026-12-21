# The combined output is used for compilation. Replace its RPATH entries
# with the individual library directories before stdenv shrinks each RPATH.
splitGstRpath() {
    local file=$1 rpath entry soname provider
    local -a paths
    IFS=: read -ra paths <<< "$(patchelf --print-rpath "$file")"
    rpath=
    for entry in "${paths[@]}"; do
        if [[ $entry != "$out/lib" && $entry != "${baseLibs:-}/lib" ]]; then
            rpath+=${rpath:+:}$entry
        fi
    done
    while read -r soname; do
        for provider in "$out" ${baseLibs:+"$baseLibs"}; do
            if [[ -f $provider/lib/$soname ]]; then
                entry=$(readlink -f "$provider/lib/$soname")
                rpath+=${rpath:+:}${entry%/*}
                # Introspection of a library can require other typelibs.
                if [[ $output == lib_* ]]; then
                    mkdir -p "${!output}/nix-support"
                    echo "${entry%/lib/*}" >> "${!output}/nix-support/propagated-build-inputs"
                fi
            fi
        done
    done < <(patchelf --print-needed "$file")
    patchelf --set-rpath "$rpath" "$file"
}

mkdir -p "$bundle/lib"
mv "$out/lib/gstreamer-1.0" "$bundle/lib/"
for output in "${!outputs[@]}"; do
    [[ $output == lib_* ]] || continue
    mkdir -p "${!output}/lib"
    for file in "$out/lib/libgst${output#lib_}"-1.0.so*; do
        mv "$file" "${!output}/lib/"
        ln -s "${!output}/lib/${file##*/}" "$file"
    done
done

for output in "${!outputs[@]}"; do
    for file in "${!output}"/lib/{libgst*-1.0.so*,gstreamer-1.0/libgst*.so}; do
        [[ -f $file && ! -L $file ]] || continue
        if [[ $output == out ]]; then
            echo "Unlisted GStreamer library $file, update modules.json" >&2
            exit 1
        fi
        splitGstRpath "$file"
    done
done

# Binary typelibs contain absolute library paths. Regenerate them from the
# installed GIR files after splitting so Python bindings see the same outputs.
if [[ -d $out/lib/girepository-1.0 ]]; then
    moveToOutput share/gir-1.0 "$out"
    test -f "$out/share/gir-1.0/GstVideo-1.0.gir"
    for gir in "$out"/share/gir-1.0/*.gir; do
        library=$(sed -n 's/.*shared-library="\([^"]*\)".*/\1/p' "$gir")
        target=$(readlink -e "$library")
        substituteInPlace "$gir" --replace-fail "$library" "$target"
        directory=${target%/*}/girepository-1.0
        mkdir -p "$directory"
        typelib=${gir##*/}
        g-ir-compiler --includedir="$out/share/gir-1.0" "$gir" -o "$directory/${typelib%.gir}.typelib"
    done
    rm -r "$out/lib/girepository-1.0"
fi
