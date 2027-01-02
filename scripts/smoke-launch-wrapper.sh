#!/usr/bin/env bash
set -euo pipefail

# Host smoke test for the Fun DraStic launch wrapper.
#
# The upstream archive is not published, so CI cannot build a real package.
# Everything UMRK actually authored is in the wrapper, so the wrapper is
# exercised against a synthetic package with a stub emulator: the seeding
# split, the language refresh, the state and log locations, the BIOS handling,
# the roster contract, and the shared-save mirror.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/fun-drastic-smoke.XXXXXX")" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

check() {
    local description="$1"
    shift
    if "$@"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $description" >&2
    fi
}

check_contains() {
    local description="$1" file="$2" needle="$3"
    if grep -qF -- "$needle" "$file" 2>/dev/null; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $description (no '$needle' in $file)" >&2
    fi
}

# --- synthetic package ------------------------------------------------------

PKG="$WORK/sd/.system/leaf/platforms/mlp1/emulators/fun-drastic"
mkdir -p "$PKG"/{bin,lib,config,fonts,language,themes,res/cursor,system,microphone,defaults} \
    "$PKG/Overlays/960x720/Template"

install -m 0755 "$ROOT_DIR/config/mlp1/launch.sh" "$PKG/launch.sh"
install -m 0644 "$ROOT_DIR/config/mlp1/defaults/user_emu.cfg" \
    "$PKG/defaults/user_emu.cfg"
install -m 0644 "$ROOT_DIR/config/mlp1/BIOS-README.txt" "$PKG/system/BIOS-README.txt"

for lib in libfundrastic.so libfundrastic-two-screens.so libSDL2-2.0.so.0 libxkbcommon.so.0 \
           libwayland-cursor.so.0 libasound.so.2; do
    : >"$PKG/lib/$lib"
    chmod 755 "$PKG/lib/$lib"
done

printf 'controls_b[CONTROL_INDEX_MENU] = 1\nunzip_roms = 1\n' \
    >"$PKG/config/drastic.cfg"
: >"$PKG/config/usrcheat.dat"
: >"$PKG/game_database.xml"
: >"$PKG/drastic_logo_0.raw"
: >"$PKG/drastic_logo_1.raw"
: >"$PKG/fonts/Nunito-Bold.ttf"
: >"$PKG/fonts/Translate.otf"
: >"$PKG/language/template.txt"
printf 'LANGUAGE=IDIOMA\n' >"$PKG/language/es_MX.txt"
printf 'LANGUAGE=语言\n' >"$PKG/language/zh_CN.txt"
: >"$PKG/themes/custom.cfg"
: >"$PKG/res/cursor/1.png"
printf 'new recording' >"$PKG/microphone/microphone.wav"
: >"$PKG/Overlays/960x720/Template/aspect_single.png"
head -c 16384 /dev/zero >"$PKG/system/drastic_bios_arm7.bin"
head -c 4096 /dev/zero >"$PKG/system/drastic_bios_arm9.bin"

# Stub emulator: records how it was invoked and writes an in-game save, which
# is what the shared-save mirror has to pick up.
cat >"$PKG/bin/drastic64" <<'STUB'
#!/usr/bin/env bash
{
    echo "argv=$*"
    echo "cwd=$PWD"
    echo "HOME=${HOME:-}"
    echo "FUN_DRASTIC_DIR=${FUN_DRASTIC_DIR:-}"
    echo "SDL_VIDEODRIVER=${SDL_VIDEODRIVER:-}"
    echo "SDL_JOYSTICK_DEVICE=${SDL_JOYSTICK_DEVICE:-<unset>}"
    echo "SDL_JOYSTICK_DISABLE_UDEV=${SDL_JOYSTICK_DISABLE_UDEV:-}"
    echo "LD_PRELOAD=${LD_PRELOAD:-}"
    echo "WMCLASS=${SDL_VIDEO_WAYLAND_WMCLASS:-}"
} >"${FUN_DRASTIC_STUB_REPORT:?}"
# The Fun DraStic hook rewrites the save path at startup: in-game saves land in
# $SDCARD_PATH/Saves/NDS/<rom name>.sram, not in backup/<rom name>.dsv. The stub
# writes where the real emulator writes, otherwise the mirror test proves
# nothing.
if [ -n "${FUN_DRASTIC_STUB_WRITE_SAVE:-}" ]; then
    mkdir -p "${SDCARD_PATH:?}/Saves/NDS"
    # The mirror decides "written this run" by comparing mtime against the
    # launcher's session marker. Where filesystem timestamps are whole seconds,
    # a write landing in the same second as the marker is not strictly newer,
    # so the save is missed and this test fails about half the time - on no
    # fault of its own. Sleeping puts a clear second between the two.
    sleep 1
    printf 'fun-drastic-save' >"$SDCARD_PATH/Saves/NDS/$FUN_DRASTIC_STUB_WRITE_SAVE"
fi
exit "${FUN_DRASTIC_STUB_RC:-0}"
STUB
chmod 755 "$PKG/bin/drastic64"

# --- synthetic SD -----------------------------------------------------------

SD="$WORK/sd"
mkdir -p "$SD/Roms/NDS" "$SD/BIOS/NDS" "$SD/.userdata/mlp1/logs" \
    "$SD/.umrk/mlp1/drastic/backup" "$SD/Saves/NDS"
ROM="$SD/Roms/NDS/A Game's Demo.nds"
printf 'rom' >"$ROM"

STATE="$SD/.userdata/mlp1/fun-drastic"
LOG="$SD/.userdata/mlp1/logs/fun-drastic.log"
REPORT="$WORK/report.txt"

run_launcher() {
    env -u SDL_JOYSTICK_DEVICE \
        PLATFORM=mlp1 \
        SDCARD_PATH="$SD" \
        USERDATA_PATH="$SD/.userdata/mlp1" \
        LOGS_PATH="$SD/.userdata/mlp1/logs" \
        BIOS_PATH="$SD/BIOS" \
        UMRK_INTERNAL_DATA_PATH="$SD/.umrk/mlp1" \
        UMRK_RUNTIME_PATH="$WORK/runtime" \
        FUN_HOOK=0 \
        LEAF_XYLEM_DISPLAY_SCREENS="$WORK/display-screens" \
        FUN_DRASTIC_STUB_REPORT="$REPORT" \
        "$@" \
        "$PKG/launch.sh" "${LAUNCH_ROM:-$ROM}"
}

# --- first launch, clean state, no Nintendo BIOS ----------------------------

# A runtime write into the release-managed emulator directory survives until
# the next update replaces it, so the package is checksummed before and after.
package_before="$(cd "$PKG" && find . -type f | LC_ALL=C sort | xargs shasum -a 256)"

run_launcher >/dev/null 2>&1

echo "== first launch on a clean state root =="
check "state root created under USERDATA_PATH" test -d "$STATE"
check "no state under UMRK_INTERNAL_DATA_PATH/fun-drastic" \
    test ! -e "$SD/.umrk/mlp1/fun-drastic"
check "support log written to LOGS_PATH" test -f "$LOG"
check "no log beside the installed package" test ! -e "$PKG/fundrastic.log"

echo "== drastic64 working-directory assets =="
for relative in config/drastic.cfg game_database.xml usrcheat.dat \
                drastic_logo_0.raw microphone/microphone.wav \
                system/drastic_bios_arm7.bin system/drastic_bios_arm9.bin \
                backup savestates profiles unzip_cache input_record cheats \
                slot2 scripts; do
    check "seeded $relative" test -e "$STATE/$relative"
done

echo "== hook assets resolved from FUN_DRASTIC_DIR =="
# This is the half the vendor launcher omits. Without it the menu has no font.
for relative in fonts/Nunito-Bold.ttf fonts/Translate.otf language/template.txt \
                language/es_MX.txt language/zh_CN.txt themes/custom.cfg Overlays/960x720/Template/aspect_single.png \
                res/cursor/1.png user_emu.cfg; do
    check "seeded $relative" test -e "$STATE/$relative"
done

# The theme default only means anything if it survives seeding verbatim, and it
# must never be re-applied over a player's own choice.
check "seeded theme default is the Leaf slot" \
    grep -qx "theme 5" "$STATE/user_emu.cfg"
printf 'theme 2\n' >"$STATE/user_emu.cfg"
run_launcher >/dev/null 2>&1
check "an existing theme choice is left alone" \
    grep -qx "theme 2" "$STATE/user_emu.cfg"

echo "== emulator environment =="
check_contains "working directory is the state root" "$REPORT" "cwd=$STATE"
check_contains "HOME is the state root" "$REPORT" "HOME=$STATE"
check_contains "FUN_DRASTIC_DIR is the state root" "$REPORT" "FUN_DRASTIC_DIR=$STATE"
check_contains "stock SDL Wayland driver" "$REPORT" "SDL_VIDEODRIVER=wayland"
check_contains "udev joystick scan stays disabled" "$REPORT" \
    "SDL_JOYSTICK_DISABLE_UDEV=1"
check_contains "ROM path with a space and apostrophe survives" "$REPORT" \
    "argv=$ROM"

echo "== one screen or two =="
# The file is there only on a board with two panels. The hook itself is a stub
# here (FUN_HOOK=0 keeps it out of the preload), so the log and the app id say
# which one was picked.
check_contains "no file: the one-screen hook" "$LOG" "hook=libfundrastic.so"
check_contains "no file: the app id as before" "$REPORT" "WMCLASS=fun-drastic"
for screens in 1 "" junk; do
    printf '%s\n' "$screens" >"$WORK/display-screens"
    run_launcher >/dev/null 2>&1
    check_contains "screens '$screens': the one-screen hook" "$LOG" "hook=libfundrastic.so"
    check_contains "screens '$screens': the app id as before" "$REPORT" "WMCLASS=fun-drastic"
done
printf '2\n' >"$WORK/display-screens"
run_launcher >/dev/null 2>&1
check_contains "screens 2: the two-screen hook" "$LOG" "hook=libfundrastic-two-screens.so"
check "screens 2: the app id the compositor places by panel" \
    grep -qx "WMCLASS=drastic" "$REPORT"
# These two preload the hook for real. It is an empty file here, which the
# loader complains about and skips.
run_launcher FUN_HOOK=1 >/dev/null 2>&1
check "screens 2: the two-screen hook is the one preloaded" \
    grep -qx "LD_PRELOAD=$PKG/lib/libfundrastic-two-screens.so" "$REPORT"
run_launcher FUN_HOOK=1 FUN_DUAL=0 >/dev/null 2>&1
check "FUN_DUAL=0: the one-screen hook is the one preloaded" \
    grep -qx "LD_PRELOAD=$PKG/lib/libfundrastic.so" "$REPORT"
run_launcher FUN_DUAL=0 >/dev/null 2>&1
check_contains "FUN_DUAL=0: the one-screen hook" "$LOG" "hook=libfundrastic.so"
check_contains "FUN_DUAL=0: the app id as before" "$REPORT" "WMCLASS=fun-drastic"
mv "$PKG/lib/libfundrastic-two-screens.so" "$WORK/held.so"
run_launcher >/dev/null 2>&1
mv "$WORK/held.so" "$PKG/lib/libfundrastic-two-screens.so"
check_contains "no two-screen hook in the package: one screen" "$LOG" "hook=libfundrastic.so"
check_contains "no two-screen hook in the package: one app id" "$REPORT" "WMCLASS=fun-drastic"
rm -f "$WORK/display-screens"

echo "== optional Nintendo BIOS =="
check "launch succeeds with no Nintendo BIOS present" test -f "$REPORT"
check_contains "absent Nintendo BIOS is logged, not fatal" "$LOG" \
    "using DraStic's free BIOS"
for forbidden in nds_bios_arm7.bin nds_bios_arm9.bin nds_firmware.bin; do
    check "no $forbidden in the package" test ! -e "$PKG/system/$forbidden"
    check "no $forbidden in the state root" test ! -e "$STATE/system/$forbidden"
done

echo "== nothing written into the release-managed package =="
package_after="$(cd "$PKG" && find . -type f | LC_ALL=C sort | xargs shasum -a 256)"
check "package directory untouched at runtime" \
    test "$package_after" = "$package_before"

# --- user configuration survives a relaunch ---------------------------------

echo "== user configuration is not refreshed on every boot =="
printf 'controls_b[CONTROL_INDEX_MENU] = 99\nunzip_roms = 0\n' \
    >"$STATE/config/drastic.cfg"
run_launcher >/dev/null 2>&1
check_contains "user drastic.cfg preserved" "$STATE/config/drastic.cfg" \
    "controls_b[CONTROL_INDEX_MENU] = 99"

# --- language files on an upgraded card -------------------------------------

echo "== an upgraded card receives the package's language files =="
# A card that ran an earlier package already has language/, which a seed-once
# rule would never touch again. Package-owned files are refreshed when missing
# or changed; a file the player added is theirs.
printf 'LANGUAGE=OLD\n' >"$STATE/language/es_MX.txt"
printf '# an older template\n' >"$STATE/language/template.txt"
rm -f "$STATE/language/zh_CN.txt"
printf 'LANGUAGE=MINE\n' >"$STATE/language/ja_JP.txt"
run_launcher >/dev/null 2>&1
for lang in es_MX.txt zh_CN.txt template.txt; do
    check "$lang matches the package" \
        cmp -s "$PKG/language/$lang" "$STATE/language/$lang"
done
check "a player-added language file is kept" \
    test -e "$STATE/language/ja_JP.txt"

# An identical file is left alone rather than rewritten on every launch. The
# state copy is backdated, so a rewrite would make it newer than the marker.
touch -t 200001010000 "$STATE/language/zh_CN.txt"
touch -t 200001020000 "$WORK/language-marker"
run_launcher >/dev/null 2>&1
check "an unchanged language file is not rewritten" \
    test -z "$(find "$STATE/language/zh_CN.txt" -newer "$WORK/language-marker")"

# --- microphone recording on an upgraded card --------------------------------

echo "== an upgraded card receives the package's microphone recording =="
# Only the recording that earlier packages shipped is replaced. That file isn't
# in this repo, so a stub gives its checksum for a stand-in.
mkdir -p "$WORK/stub"
cat >"$WORK/stub/sha256sum" <<'STUB'
#!/usr/bin/env bash
if [ "$(cat)" = "old recording" ]; then
    echo "13e3f3a0f5e68759fbf7a599d54398627d48a04b53d1c88d84173dcbb8cfc28f  -"
else
    echo "0000000000000000000000000000000000000000000000000000000000000000  -"
fi
STUB
chmod 755 "$WORK/stub/sha256sum"
printf 'old recording' >"$STATE/microphone/microphone.wav"
run_launcher PATH="$WORK/stub:$PATH" >/dev/null 2>&1
check "the old recording is replaced" \
    cmp -s "$PKG/microphone/microphone.wav" "$STATE/microphone/microphone.wav"
check "no half-made copy is left" \
    test ! -e "$STATE/microphone/microphone.wav.new"
printf 'the player blowing' >"$STATE/microphone/microphone.wav"
run_launcher PATH="$WORK/stub:$PATH" >/dev/null 2>&1
check_contains "the player's own recording is kept" \
    "$STATE/microphone/microphone.wav" "the player blowing"

# --- user-supplied Nintendo BIOS --------------------------------------------

echo "== user-supplied Nintendo BIOS is imported into private state =="
head -c 16384 /dev/zero >"$SD/BIOS/NDS/nds_bios_arm7.bin"
head -c 4096 /dev/zero >"$SD/BIOS/NDS/nds_bios_arm9.bin"
run_launcher >/dev/null 2>&1
check "arm7 dump imported" test -f "$STATE/system/nds_bios_arm7.bin"
check "arm9 dump imported" test -f "$STATE/system/nds_bios_arm9.bin"
check "firmware still absent" test ! -e "$STATE/system/nds_firmware.bin"
check "dumps not copied into the package" \
    test ! -e "$PKG/system/nds_bios_arm7.bin"
rm -f "$SD/BIOS/NDS/nds_bios_arm7.bin" "$SD/BIOS/NDS/nds_bios_arm9.bin"

# --- inherited controller roster --------------------------------------------

echo "== inherited Jawaka roster wins =="
roster="/dev/input/event9:/dev/input/event3"
env PLATFORM=mlp1 \
    SDCARD_PATH="$SD" \
    USERDATA_PATH="$SD/.userdata/mlp1" \
    LOGS_PATH="$SD/.userdata/mlp1/logs" \
    BIOS_PATH="$SD/BIOS" \
    UMRK_INTERNAL_DATA_PATH="$SD/.umrk/mlp1" \
    UMRK_RUNTIME_PATH="$WORK/runtime" \
    FUN_HOOK=0 \
    FUN_DRASTIC_STUB_REPORT="$REPORT" \
    SDL_JOYSTICK_DEVICE="$roster" \
    "$PKG/launch.sh" "$ROM" >/dev/null 2>&1
check_contains "roster passed through unchanged" "$REPORT" \
    "SDL_JOYSTICK_DEVICE=$roster"

# --- shared in-game saves ---------------------------------------------------

echo "== in-game saves are shared with the primary DraStic package =="
# The two packages store the same DeSmuME bytes under different names:
# primary DraStic backup/<name>.dsv, Fun DraStic Saves/NDS/<name>.sram.
# The mirror is scoped to the ROM being launched, so it is keyed on the test
# ROM's own base name.
PRIMARY_BACKUP="$SD/.umrk/mlp1/drastic/backup"
FD_SAVES="$SD/Saves/NDS"
ROM_BASE="A Game's Demo"
printf 'primary-save' >"$PRIMARY_BACKUP/$ROM_BASE.dsv"
run_launcher FUN_DRASTIC_STUB_WRITE_SAVE="$ROM_BASE.sram" >/dev/null 2>&1
check "primary .dsv imported as .sram before launch" \
    test -f "$FD_SAVES/$ROM_BASE.sram"
check "Fun DraStic .sram exported as .dsv after exit" \
    test -f "$PRIMARY_BACKUP/$ROM_BASE.dsv"
check_contains "exported save has the emulator's bytes" \
    "$PRIMARY_BACKUP/$ROM_BASE.dsv" "fun-drastic-save"
check "savestates are not shared" test ! -e "$SD/.umrk/mlp1/drastic/savestates"

echo "== the mirror never touches another game's save =="
# These are the user's real saves in production. A session for one game must
# not read, rewrite, or invent a file for any other.
printf 'other-game' >"$PRIMARY_BACKUP/Some Other Game.dsv"
other_before="$(shasum -a 256 "$PRIMARY_BACKUP/Some Other Game.dsv" | cut -d" " -f1)"
# A leftover .sram belonging to some other game - nothing this session touches
# it, so nothing about it may reach the other package's save folder.
printf 'truncated' >"$FD_SAVES/A Game's Demo (USA.sram"
run_launcher >/dev/null 2>&1
other_after="$(shasum -a 256 "$PRIMARY_BACKUP/Some Other Game.dsv" | cut -d" " -f1)"
check "an unrelated game's save is untouched" test "$other_before" = "$other_after"
check "no .sram for an unrelated game is created" \
    test ! -e "$FD_SAVES/Some Other Game.sram"
check "a truncated archive save is not exported as junk" \
    test ! -e "$PRIMARY_BACKUP/A Game's Demo (USA.dsv"

echo "== the mirror is idempotent =="
# Preserving mtime is what stops every launch from rewriting the other
# package's saves when nothing was played.
before="$(ls -lT "$PRIMARY_BACKUP/$ROM_BASE.dsv" 2>/dev/null || ls -l --full-time "$PRIMARY_BACKUP/$ROM_BASE.dsv")"
run_launcher >/dev/null 2>&1
after="$(ls -lT "$PRIMARY_BACKUP/$ROM_BASE.dsv" 2>/dev/null || ls -l --full-time "$PRIMARY_BACKUP/$ROM_BASE.dsv")"
check "an unplayed session does not rewrite the primary save" \
    test "$before" = "$after"

echo "== the save-name rule matches what Fun DraStic actually does =="
# Fun DraStic names the save after the ROM's own base name, exactly as the
# primary DraStic package does - only the directory and the extension differ.
# The mirror has to follow that or sharing silently does nothing.
#
# It once cut the name short, which left the emulator writing under a name the
# mirror does not predict and produced a second save beside the imported one;
# the check below is what keeps that from coming back.
TAGGED="$SD/Roms/NDS/Mario Kart DS (USA Australia) (EnFrDeEsIt).nds"
printf 'rom' >"$TAGGED"
printf 'tagged-primary' >"$PRIMARY_BACKUP/Mario Kart DS (USA Australia) (EnFrDeEsIt).dsv"
env -u SDL_JOYSTICK_DEVICE PLATFORM=mlp1 SDCARD_PATH="$SD" \
    USERDATA_PATH="$SD/.userdata/mlp1" LOGS_PATH="$SD/.userdata/mlp1/logs" \
    BIOS_PATH="$SD/BIOS" UMRK_INTERNAL_DATA_PATH="$SD/.umrk/mlp1" \
    UMRK_RUNTIME_PATH="$WORK/runtime" FUN_HOOK=0 \
    FUN_DRASTIC_STUB_REPORT="$REPORT" \
    FUN_DRASTIC_STUB_WRITE_SAVE="Mario Kart DS (USA Australia) (EnFrDeEsIt).sram" \
    "$PKG/launch.sh" "$TAGGED" >/dev/null 2>&1
check "import uses the ROM's own name, the one the emulator looks for" \
    test -f "$FD_SAVES/Mario Kart DS (USA Australia) (EnFrDeEsIt).sram"
check "no shortened duplicate appears beside it" \
    test ! -e "$FD_SAVES/Mario Kart DS (USA Australia.sram"
check_contains "export lands under the same name the other package reads" \
    "$PRIMARY_BACKUP/Mario Kart DS (USA Australia) (EnFrDeEsIt).dsv" "fun-drastic-save"
check "no junk save under a shortened name" \
    test ! -e "$PRIMARY_BACKUP/Mario Kart DS (USA Australia.dsv"

echo "== a changed naming rule is caught, not silently skipped =="
rm -f "$FD_SAVES"/*.sram "$PRIMARY_BACKUP/Unexpected Name.dsv"
UNEXPECTED="$SD/Roms/NDS/Unexpected Name.nds"
printf 'rom' >"$UNEXPECTED"
printf 'primary' >"$PRIMARY_BACKUP/Unexpected Name.dsv"
env -u SDL_JOYSTICK_DEVICE PLATFORM=mlp1 SDCARD_PATH="$SD" \
    USERDATA_PATH="$SD/.userdata/mlp1" LOGS_PATH="$SD/.userdata/mlp1/logs" \
    BIOS_PATH="$SD/BIOS" UMRK_INTERNAL_DATA_PATH="$SD/.umrk/mlp1" \
    UMRK_RUNTIME_PATH="$WORK/runtime" FUN_HOOK=0 \
    FUN_DRASTIC_STUB_REPORT="$REPORT" \
    FUN_DRASTIC_STUB_WRITE_SAVE="Something Else Entirely.sram" \
    "$PKG/launch.sh" "$UNEXPECTED" >/dev/null 2>&1
check_contains "the mismatch is logged" "$LOG" "the naming rule has changed"
check_contains "the round trip still completes" \
    "$PRIMARY_BACKUP/Unexpected Name.dsv" "fun-drastic-save"

echo "== sharing can be switched off =="
rm -f "$PRIMARY_BACKUP/$ROM_BASE.dsv" "$FD_SAVES/$ROM_BASE.sram"
run_launcher FUN_DRASTIC_SHARE_SAVES=0 \
    FUN_DRASTIC_STUB_WRITE_SAVE="$ROM_BASE.sram" >/dev/null 2>&1
check "no export when sharing is disabled" \
    test ! -e "$PRIMARY_BACKUP/$ROM_BASE.dsv"

# --- exit status ------------------------------------------------------------

echo "== emulator exit status is propagated =="
set +e
run_launcher FUN_DRASTIC_STUB_RC=3 >/dev/null 2>&1
rc=$?
set -e
check "non-zero exit code reaches Jawaka" test "$rc" -eq 3

# --- argument handling ------------------------------------------------------

echo "== archived ROMs are extracted before launch =="

# The hook reads the NDS game code out of the file it is handed, so a .zip has
# to be opened here or the cheat menu can never match anything. The base name
# has to survive the extraction, because the save name is derived from it.
check "zip is available to build the fixture" bash -c 'command -v zip >/dev/null'

ZIP_BASE="Contra 4 (USA) (Rev 1)"
ZIP_ROM="$SD/Roms/NDS/$ZIP_BASE.zip"
printf 'nds-rom-body' >"$WORK/$ZIP_BASE.nds"
(cd "$WORK" && zip -q "$ZIP_ROM" "$ZIP_BASE.nds")

EXTRACTED="$STATE/unzip_cache/leaf/$ZIP_BASE.nds"
# A primary DraStic save for the same game, so the import has something to land
# on and the name it lands under can be seen.
printf 'contra-primary' >"$PRIMARY_BACKUP/$ZIP_BASE.dsv"
LAUNCH_ROM="$ZIP_ROM" run_launcher >/dev/null 2>&1
check_contains "a zipped ROM is launched as the extracted .nds" "$REPORT" \
    "argv=$EXTRACTED"
check "the extracted ROM keeps the archive's base name" test -f "$EXTRACTED"
check "the extracted ROM is the archive's content" \
    test "$(cat "$EXTRACTED")" = "nds-rom-body"

# The whole point of keeping the base name: the save is named after the ROM the
# player picked, never after the path handed to the emulator, so extraction
# must not move it. It used to be cut short, which left a second save beside
# the imported one - the second check is what keeps that from coming back.
check "the save is named after the archive's own base name" \
    test -f "$FD_SAVES/$ZIP_BASE.sram"
check "no shortened duplicate appears beside it" \
    test ! -e "$FD_SAVES/Contra 4 (USA.sram"
rm -f "$PRIMARY_BACKUP/$ZIP_BASE.dsv" "$FD_SAVES/$ZIP_BASE.sram"

# A second game must not leave the first one's 32 MB behind.
ZIP_BASE2="Metal Slug 7 (Europe)"
ZIP_ROM2="$SD/Roms/NDS/$ZIP_BASE2.zip"
printf 'other-rom' >"$WORK/$ZIP_BASE2.nds"
(cd "$WORK" && zip -q "$ZIP_ROM2" "$ZIP_BASE2.nds")
LAUNCH_ROM="$ZIP_ROM2" run_launcher >/dev/null 2>&1
check "the extraction cache holds one ROM at a time" \
    test ! -e "$EXTRACTED"
check "the newly launched ROM is the one cached" \
    test -f "$STATE/unzip_cache/leaf/$ZIP_BASE2.nds"

echo "== archives that cannot be extracted still launch =="

# Every one of these fell back to the old behaviour before this block existed,
# and a fallback that fails to launch would be worse than no cheats.
NO_ROM_ZIP="$SD/Roms/NDS/Empty (USA).zip"
printf 'readme' >"$WORK/readme.txt"
(cd "$WORK" && zip -q "$NO_ROM_ZIP" "readme.txt")
LAUNCH_ROM="$NO_ROM_ZIP" run_launcher >/dev/null 2>&1
check_contains "a zip with no .nds is handed over as-is" "$REPORT" \
    "argv=$NO_ROM_ZIP"
check_contains "and says why" "$LOG" "no .nds inside"

SEVEN_ZIP="$SD/Roms/NDS/Some Game (USA).7z"
printf 'not-a-zip' >"$SEVEN_ZIP"
LAUNCH_ROM="$SEVEN_ZIP" run_launcher >/dev/null 2>&1
check_contains "a .7z is left alone" "$REPORT" "argv=$SEVEN_ZIP"

LAUNCH_ROM="$ZIP_ROM" FUN_DRASTIC_UNZIP_ROMS=0 run_launcher >/dev/null 2>&1
check_contains "extraction can be switched off" "$REPORT" "argv=$ZIP_ROM"

LAUNCH_ROM="$ROM" run_launcher >/dev/null 2>&1
check_contains "a raw .nds is untouched" "$REPORT" "argv=$ROM"

echo "== argument handling =="
set +e
"$PKG/launch.sh" >/dev/null 2>&1
no_args_rc=$?
"$PKG/launch.sh" "$WORK/does-not-exist.nds" >/dev/null 2>&1
missing_rom_rc=$?
set -e
check "missing argument is rejected" test "$no_args_rc" -eq 2
check "missing ROM is rejected" test "$missing_rom_rc" -eq 1

# --- unavailable run log ----------------------------------------------------

echo "== an unavailable run log cannot remove /dev/null =="
# A directory at run.log forces the fallback even when this test runs as root.
# Intercept rm so a regression records the attempted deletion without touching
# the host's real device node.
mkdir -p "$WORK/runtime/fun-drastic/run.log" "$WORK/bin"
cat >"$WORK/bin/rm" <<'RM'
#!/bin/sh
for arg in "$@"; do
    if [ "$arg" = /dev/null ]; then
        printf 'attempted deletion\n' >"$NULL_DELETE_REPORT"
        exit 1
    fi
done
exec /bin/rm "$@"
RM
chmod 755 "$WORK/bin/rm"
rm -f "$REPORT"
run_launcher PATH="$WORK/bin:$PATH" NULL_DELETE_REPORT="$WORK/null-delete" \
    >/dev/null 2>&1
check "emulator still runs without a run log" test -f "$REPORT"
check "cleanup never tries to remove /dev/null" test ! -e "$WORK/null-delete"

# --- input roster policy ----------------------------------------------------

if [ -f "$ROOT_DIR/../Leaf/scripts/validate-input-roster-policy.py" ]; then
    echo "== Leaf input-roster policy =="
    check "wrapper passes the roster policy" python3 \
        "$ROOT_DIR/../Leaf/scripts/validate-input-roster-policy.py" \
        "$ROOT_DIR/config/mlp1/launch.sh"
fi

if [ -f "$ROOT_DIR/../Leaf/scripts/validate-logsafe-wrappers.py" ]; then
    echo "== Leaf log-safety policy =="
    check "wrapper passes the log-safety policy" python3 \
        "$ROOT_DIR/../Leaf/scripts/validate-logsafe-wrappers.py" \
        "$ROOT_DIR/config/mlp1/launch.sh"
fi

echo
printf '%s checks passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
