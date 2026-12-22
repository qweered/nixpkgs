# Run against the same frontend Kbuild used for the kernel configuration.
set -euo pipefail
conf=$(realpath "$1")
transitional=false
if grep -q 'define SYMBOL_TRANS ' scripts/kconfig/expr.h; then
    transitional=true
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
export NIXPKGS_SETTINGS="$PWD/settings"
export AUTO_MODULES=1 PREFER_BUILTIN=0 ignoreConfigErrors=0
unset KCONFIG_CONFIG KCONFIG_ALLCONFIG

# Each request consists of a name (optionally prefixed with ?) and a value.
settings() {
    : > settings
    while (( $# )); do
        printf '%s\t%s\n' "$1" "$2" >> settings
        shift 2
    done
}

generate() {
    "$conf" --defconfig=seed Kconfig
}

reject() {
    if generate 2>errors; then
        echo "Expected failure with the following settings" >&2
        cat settings >&2
        exit 1
    fi
    grep -Fq "$1" errors || { cat errors >&2; exit 1; }
}

absent() {
    if grep -q "$1" "$2"; then
        echo "Unexpected $1 in $2" >&2
        exit 1
    fi
}

expect() {
    grep -Fxq "$1" .config || {
        echo "Expected $1" >&2
        cat .config >&2
        exit 1
    }
}

cat > Kconfig <<'EOF'
config MODULES
    bool "Modules"
    modules
config FOLLOW
    bool "Follow driver"
    default DRIVER
config DRIVER
    tristate "Driver"
    depends on ENABLE
config ENABLE
    bool "Enable"
config BUILTIN
    tristate "Prefer built-in after enabling driver"
    default y if FOLLOW
config TEXT
    string "Text"
    default "not empty"
config ADDR
    hex "Address"
    default 0x0
config SIZE
    int "Size"
    default 0
    range 0 0
EOF

echo CONFIG_MODULES=y > seed
settings ENABLE y TEXT '' ADDR ff
generate
expect CONFIG_FOLLOW=y
expect CONFIG_DRIVER=m
expect CONFIG_BUILTIN=m
expect 'CONFIG_TEXT=""'
expect CONFIG_ADDR=0xff
PREFER_BUILTIN=1 generate
expect CONFIG_BUILTIN=y

settings TEXT ' a # "quote" \ ' DRIVER n
generate
expect 'CONFIG_TEXT=" a # \"quote\" \\ "'
settings TEXT 0
generate
expect 'CONFIG_TEXT="0"'
settings TEXT $'left\tright' ADDR 0x10
generate
expect $'CONFIG_TEXT="left\tright"'
expect CONFIG_ADDR=0x10
settings ENABLE yes
reject 'invalid bool'
settings SIZE 1junk
reject 'invalid integer'
settings SIZE 1 DRIVER n MISSING n '?OPTIONAL' y
reject 'error: unused option: MISSING (unknown symbol'
grep -Fq "wanted '1', got '0'" errors
grep -Fq 'warning: unused option: OPTIONAL' errors
absent 'unused option: DRIVER' errors
ignoreConfigErrors=1 generate 2>errors
absent 'error:' errors

echo CONFIG_DRIVER=y >> seed
settings ENABLE y
generate
expect CONFIG_DRIVER=m
PREFER_BUILTIN=1 generate
expect CONFIG_DRIVER=y
AUTO_MODULES=0 generate
expect CONFIG_DRIVER=y
settings ENABLE y MODULES n
generate
expect '# CONFIG_MODULES is not set'
expect CONFIG_DRIVER=y
settings ENABLE y DRIVER n
generate
expect '# CONFIG_DRIVER is not set'
echo CONFIG_DRIVER=y > seed
settings ENABLE y
generate
expect CONFIG_DRIVER=y

# The temporary MIPS board probe must not receive overrides or auto modules.
printf 'CONFIG_MODULES=y\nCONFIG_ENABLE=y\n' > .config.probe
settings TEXT custom
KCONFIG_CONFIG=.config.probe "$conf" --olddefconfig Kconfig
grep -Fxq '# CONFIG_DRIVER is not set' .config.probe
grep -Fxq 'CONFIG_TEXT="not empty"' .config.probe
cp .config.probe .config
"$conf" --olddefconfig Kconfig
expect 'CONFIG_TEXT="custom"'
expect CONFIG_DRIVER=m
"$conf" --allnoconfig Kconfig
expect 'CONFIG_TEXT="not empty"'

cat > Kconfig <<'EOF'
choice
    prompt "Timer tick handling"
config PERIODIC
    bool "Periodic"
config IDLE
    bool "Tickless idle"
config FULL
    bool "Full dynticks"
    depends on SMP
endchoice
config SMP
    bool "SMP"
EOF
printf 'CONFIG_IDLE=y\n# CONFIG_FULL is not set\n' > seed
settings '?FULL' y
generate 2>errors
expect CONFIG_IDLE=y
grep -Fq 'unmet dependencies' errors
settings FULL y SMP y
generate
expect CONFIG_FULL=y
settings IDLE n
generate
expect CONFIG_PERIODIC=y
settings '?FULL' y IDLE n
generate 2>errors
expect CONFIG_PERIODIC=y
settings IDLE y FULL y
reject 'conflicting choice: IDLE and FULL'

if "$transitional"; then
    cat > Kconfig <<'EOF'
config MODULES
    bool "Modules"
    modules
config OLD_NAME
    tristate
    transitional
config NEW_NAME
    tristate "Renamed driver"
    default OLD_NAME
config DRIVER
    tristate "Driver"
    depends on OLD_NAME
config OLD_TEXT
    string
    transitional
config NEW_TEXT
    string "Text"
    default OLD_TEXT
config OLD_BOOL
    bool
    transitional
EOF
    echo CONFIG_MODULES=y > seed
    settings
    generate
    absent '^CONFIG_DRIVER=m' .config
    echo CONFIG_OLD_NAME=m >> seed
    generate
    expect CONFIG_DRIVER=m
    settings OLD_NAME n OLD_TEXT legacy NEW_TEXT current
    generate
    expect '# CONFIG_NEW_NAME is not set'
    expect 'CONFIG_NEW_TEXT="current"'
    settings OLD_NAME m OLD_TEXT 'legacy # value'
    generate
    expect CONFIG_DRIVER=m
    expect 'CONFIG_NEW_TEXT="legacy # value"'
    absent '^CONFIG_OLD_' .config
    settings '?OLD_NAME' y
    generate
    expect CONFIG_NEW_NAME=y
    settings OLD_BOOL m
    reject 'invalid bool'
    settings OLD_BOOL yes
    reject 'invalid bool'
fi
