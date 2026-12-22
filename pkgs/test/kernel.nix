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

  acceptsConfig =
    args: (builtins.tryEval (lts_kernel.override args).configfile.structuredConfig).success;

  parseExtraConfig = import ../os-specific/linux/kernel/parse-extra-config.nix {
    inherit lib;
  } "test";

  failures = lib.runTests {
    testMonolithicKernel =
      let
        kernel = lts_kernel.override {
          enableCommonConfig = false;
          autoModules = false;
          defconfig = "allnoconfig";
          structuredExtraConfig.EXPERT = lib.kernel.yes;
          structuredExtraConfig.MODULES = lib.kernel.no;
          kernelPatches = [
            {
              patch = null;
              structuredExtraConfig.FW_LOADER = lib.kernel.no;
            }
          ];
        };
      in
      {
        expr = {
          modules = kernel.config.isEnabled "MODULES";
          firmware = kernel.config.isEnabled "FW_LOADER";
          build = lib.elem "modules" kernel.buildFlags;
          install = lib.elem "modules_install" kernel.installTargets;
          stableOutputs = kernel.outputs == lts_kernel.outputs;
        };
        expected = {
          modules = false;
          firmware = false;
          build = false;
          install = false;
          stableOutputs = true;
        };
      };

    testUnsetBuildSettings =
      let
        kernel = lts_kernel.override {
          enableCommonConfig = false;
          structuredExtraConfig.MODULES = lib.kernel.unset;
        };
      in
      {
        expr = kernel.config.isYes "MODULES" && kernel.config.isYes "FW_LOADER";
        expected = true;
      };

    testNormalizedSettings =
      let
        kernel = lts_kernel.override {
          enableCommonConfig = false;
          structuredExtraConfig = with lib.kernel; {
            RUST = yes // freeform "n";
            TEXT = option (freeform " # ");
            EMPTY = freeform "";
            UNSET = unset;
          };
        };
      in
      {
        expr = {
          inherit (kernel) withRust;
          inherit (kernel.configfile) settings;
        };
        expected = {
          withRust = false;
          settings = {
            RUST = {
              value = "n";
              optional = false;
            };
            TEXT = {
              value = " # ";
              optional = true;
            };
            EMPTY = {
              value = "";
              optional = false;
            };
          };
        };
      };

    testFreeformRust = {
      expr =
        (lts_kernel.override {
          structuredExtraConfig.RUST = lib.mkForce (lib.kernel.freeform "y");
          structuredExtraConfig.UNRELATED.freeform = throw "withRust forced an unrelated setting";
        }).withRust;
      expected = true;
    };

    testLegacyOverrides = {
      expr = parseExtraConfig "TEXT one\nTEXT? two words # comment\nEMPTY";
      expected = {
        TEXT = {
          value = "two words";
          optional = true;
        };
        EMPTY = {
          value = "";
          optional = false;
        };
      };
    };

    testInvalidLegacySetting = {
      expr = (builtins.tryEval (parseExtraConfig "TEXT? ok\nBAD=value")).success;
      expected = false;
    };

    testRejectExtraStructuredConfig = {
      expr = acceptsConfig { extraStructuredConfig = { }; };
      expected = false;
    };

    testRejectPatchExtraStructuredConfig = {
      expr = acceptsConfig {
        kernelPatches = [
          {
            patch = null;
            extraStructuredConfig = { };
          }
        ];
      };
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
