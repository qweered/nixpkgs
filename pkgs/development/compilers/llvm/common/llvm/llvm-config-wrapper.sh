#!@shell@
# shellcheck disable=SC2239

linkStatic=
for argument in "$@"; do
  if [[ "$argument" == --link-static ]]; then
    linkStatic=1
    break
  fi
done

if [[ -n "$linkStatic" ]]; then
  output="$("@llvmConfig@" "$@")"
  status=$?
  if (( status != 0 )); then
    exit "$status"
  fi
  libDir=@libDir@
  staticDir=@staticDir@
  printf '%s\n' "${output//$libDir/$staticDir}"
else
  exec "@llvmConfig@" "$@"
fi
