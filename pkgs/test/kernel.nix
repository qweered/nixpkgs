# make sure to use NON EXISTING kernel settings else they may conflict with
# common-config.nix
{ lib, pkgs }:

let
  lts_kernel = pkgs.linuxPackages.kernel;

  # to see the result once the module transformed the lose structured config
  getConfig =
    structuredConfig:
    (lts_kernel.override {
      structuredExtraConfig = structuredConfig;
    }).configfile.structuredConfig;

  mandatoryVsOptionalConfig = lib.mkMerge [
    { NIXOS_FAKE_USB_DEBUG = lib.kernel.yes; }
    { NIXOS_FAKE_USB_DEBUG = lib.kernel.option lib.kernel.yes; }
  ];

  freeformConfig = lib.mkMerge [
    { NIXOS_FAKE_MMC_BLOCK_MINORS = lib.kernel.freeform "32"; } # same as default, won't trigger any error
    { NIXOS_FAKE_MMC_BLOCK_MINORS = lib.kernel.freeform "64"; } # will trigger an error but the message is not great:
  ];

  mkDefaultWorksConfig = lib.mkMerge [
    { "NIXOS_TEST_BOOLEAN" = lib.kernel.yes; }
    { "NIXOS_TEST_BOOLEAN" = lib.mkDefault lib.kernel.no; }
  ];

  allOptionalRemainOptional = lib.mkMerge [
    { NIXOS_FAKE_USB_DEBUG = lib.kernel.option lib.kernel.yes; }
    { NIXOS_FAKE_USB_DEBUG = lib.kernel.option lib.kernel.yes; }
  ];

  failures = lib.runTests {
    testRustToolchainMatchesGenerator =
      let
        kernel = lts_kernel.override {
          enableCommonConfig = false;
          structuredExtraConfig.RUST = lib.kernel.freeform "y";
        };
      in
      {
        expr = kernel.withRust && kernel.configfile.settings == "RUST\ty\n";
        expected = true;
      };

    testGeneratorInput = {
      expr =
        (lts_kernel.override {
          enableCommonConfig = false;
          structuredExtraConfig = with lib.kernel; {
            EMPTY = freeform "";
            OFF = no;
            SKIP = unset;
            TEXT = option (freeform "  a # b\t ");
          };
        }).configfile.settings;
      expected = "EMPTY\t\nOFF\tn\n?TEXT\t  a # b\t \n";
    };

    testGeneratorInvalidLine = {
      expr =
        (builtins.tryEval
          (lts_kernel.override {
            enableCommonConfig = false;
            structuredExtraConfig.TEXT = lib.kernel.freeform "x\nCONFIG_OTHER=y";
          }).configfile.settings
        ).success;
      expected = false;
    };

    testLegacySettings = {
      expr = import ../os-specific/linux/kernel/parse-extra-config.nix {
        inherit lib;
      } "test" "TEXT one\nTEXT? two words # comment\nEMPTY\n";
      expected = {
        TEXT = {
          optional = true;
          value = "two words";
        };
        EMPTY = {
          optional = false;
          value = "";
        };
      };
    };

    testInvalidLegacySetting = {
      expr =
        (builtins.tryEval (
          import ../os-specific/linux/kernel/parse-extra-config.nix { inherit lib; } "test" "BAD=value"
        )).success;
      expected = false;
    };

    testEasy = {
      expr = (getConfig { NIXOS_FAKE_USB_DEBUG = lib.kernel.yes; }).NIXOS_FAKE_USB_DEBUG;
      expected = {
        tristate = "y";
        optional = false;
        freeform = null;
      };
    };

    # mandatory flag should win over optional
    testMandatoryCheck = {
      expr = (getConfig mandatoryVsOptionalConfig).NIXOS_FAKE_USB_DEBUG.optional;
      expected = false;
    };

    testYesWinsOverNo = {
      expr = (getConfig mkDefaultWorksConfig)."NIXOS_TEST_BOOLEAN".tristate;
      expected = "y";
    };

    testAllOptionalRemainOptional = {
      expr = (getConfig allOptionalRemainOptional)."NIXOS_FAKE_USB_DEBUG".optional;
      expected = true;
    };

    # check that freeform options are unique
    # Should trigger
    # > The option `settings.NIXOS_FAKE_MMC_BLOCK_MINORS.freeform' has conflicting definitions, in `<unknown-file>' and `<unknown-file>'
    testTreeform =
      let
        res = builtins.tryEval ((getConfig freeformConfig).NIXOS_FAKE_MMC_BLOCK_MINORS.freeform);
      in
      {
        expr = res.success;
        expected = false;
      };

  };
in

lib.debug.throwTestFailures {
  inherit failures;
  description = "kernel unit tests";
}
