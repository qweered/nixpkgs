{
  lib,
  writeResolvedShellApplication,
  fetchurl,
  bash,
  gawk,
  binutils,
  coreutils,
  file,
  findutils,
  glibc,
  gnugrep,
  gnused,
  net-tools,
  openssh,
  postgresql,
  ps,
  util-linux,
  which,
}:

writeResolvedShellApplication (finalAttrs: {
  pname = "unix-privesc-check";
  version = "1.4";

  src = fetchurl {
    url = "https://pentestmonkey.net/tools/unix-privesc-check/unix-privesc-check-${finalAttrs.version}.tar.gz";
    hash = "sha256-4fhef2n6ut0jdWo9dqDj2GSyHih2O2DOLmGBKQ0cGWk=";
  };

  patches = [
    ./unix-privesc-check.patch # https://github.com/NixOS/nixpkgs/pull/287629#issuecomment-1944428796
  ];

  installScripts."unix-privesc-check" = "bin/unix-privesc-check";

  interpreter = "${bash}/bin/bash";

  buildInputs = [
    gawk
    binutils # for strings command
    coreutils
    file
    findutils # for xargs command
    glibc # for ldd command
    gnugrep
    gnused
    net-tools
    openssh
    postgresql # for psql command
    ps
    util-linux # for swapon command
    which
  ];

  # `passwd` and `mount` are typically setuid wrappers on the user's
  # system — we leave them bare so the runtime PATH (incl. NixOS
  # `/run/wrappers/bin`) provides them. `lanscan` is HP-UX-only and
  # never reachable on Linux. Originally tagged as `fake.external`.
  rusholveFlags = [
    "--map"
    "passwd=passwd"
    "--map"
    "mount=mount"
    "--map"
    "lanscan=lanscan"
  ];

  meta = {
    description = "Find misconfigurations that could allow local unprivilged users to escalate privileges to other users or to access local apps";
    mainProgram = "unix-privesc-check";
    homepage = "https://pentestmonkey.net/tools/audit/unix-privesc-check";
    maintainers = [ ];
    platforms = lib.platforms.unix;
    license = lib.licenses.gpl2Plus;
  };
})
