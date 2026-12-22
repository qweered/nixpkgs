# Parse the deprecated line-based kernel configuration. Later lines win.
{ lib }:
source: text:
let
  parseLine =
    number: line:
    let
      setting = lib.trim (lib.head (lib.splitString "#" line));
      match = builtins.match "([A-Za-z0-9_]+)([?]?)([[:space:]]+(.*))?" setting;
    in
    if setting == "" then
      { }
    else if match == null then
      throw "invalid extraConfig line ${toString number} in ${source}: ${setting}"
    else
      {
        ${builtins.elemAt match 0} = {
          optional = builtins.elemAt match 1 == "?";
          # Regex captures lose the string context of store paths.
          value = lib.strings.addContextFrom line (lib.defaultTo "" (builtins.elemAt match 3));
        };
      };
in
lib.mergeAttrsList (lib.imap1 parseLine (lib.splitString "\n" text))
