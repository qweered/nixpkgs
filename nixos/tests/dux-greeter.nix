{ lib, ... }:
{
  name = "dux-greeter";

  meta.maintainers = with lib.maintainers; [ johnrtitor ];

  nodes.machine = {
    programs.niri.enable = true;

    services.displayManager.dux-greeter = {
      enable = true;
      # The compositor is detected from the enabled compositor module.
    };

    # Starting the actual greeter needs a GPU; this test covers the cache
    # directory setup performed before greetd launches it.
    services.greetd.enable = lib.mkForce false;
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")

    with subtest("cache ownership is migrated recursively"):
        # State left behind by a previous greeter user, hidden entries included.
        machine.succeed(
            "install -d -m 0700 -o nobody -g nogroup /var/lib/dms-greeter/.cache/dms-greeter-shell"
        )
        machine.succeed("systemd-tmpfiles --create")
        machine.succeed(
            "test \"$(stat -c '%U:%G' /var/lib/dms-greeter/.cache/dms-greeter-shell)\" = dms-greeter:dms-greeter"
        )
  '';
}
