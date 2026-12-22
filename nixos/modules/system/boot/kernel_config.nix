{ lib, config, ... }:

with lib;
let
  mergeFalseByDefault =
    locs: defs:
    if defs == [ ] then
      abort "This case should never happen."
    else if elem false (getValues defs) then
      false
    else
      true;

  kernelItem = types.submodule {
    options = {
      tristate = mkOption {
        type = types.enum [
          "y"
          "m"
          "n"
          null
        ];
        default = null;
        internal = true;
        visible = true;
        description = ''
          Use this field for tristate kernel options expecting a "y" or "m" or "n".
        '';
      };

      freeform = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = ''MMC_BLOCK_MINORS.freeform = "32";'';
        description = ''
          Freeform description of a kernel configuration item value.
        '';
      };

      optional = mkOption {
        type = types.bool // {
          merge = mergeFalseByDefault;
        };
        default = false;
        description = ''
          Whether option should generate a failure when unused.
          Upon merging values, mandatory wins over optional.
        '';
      };
    };
  };

  # Keep the legacy text representation for callers of intermediateNixConfig.
  mkConfigLine =
    key: item:
    let
      val = if item.freeform != null then item.freeform else item.tristate;
    in
    optionalString (val != null)
      "${key}${optionalString item.optional "?"}${optionalString (val != "") " ${val}"}\n";

in
{

  options = {

    intermediateNixConfig = mkOption {
      readOnly = true;
      type = types.lines;
      example = ''
        USB? y
        DEBUG n
        LOCALVERSION
      '';
      description = ''
        The structured kernel settings rendered in the legacy `extraConfig`
        format. The kernel builder consumes `settings` directly so that string
        values can contain whitespace and comment characters.
      '';
    };

    settings = mkOption {
      type = types.attrsOf kernelItem;
      example = literalExpression ''
        with lib.kernel; {
               "9P_NET" = yes;
               USB = option yes;
               MMC_BLOCK_MINORS = freeform "32";
             }'';
      description = ''
        Structured kernel configuration.
      '';
    };
  };

  config = {
    intermediateNixConfig = concatStrings (mapAttrsToList mkConfigLine config.settings);
  };
}
