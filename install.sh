#!/bin/bash
# Builds OMP Live on this Mac and sets it up
set -eo pipefail
cd "$(dirname "$0")"

usage="Usage: ./install.sh           Build the app, put it in ~/Applications and hook it into omp
       ./install.sh --remove  Take out the app, its omp extension and its data
       ./install.sh --help    Show this"
case "$#:$1" in
  0:) remove=0 ;;
  1:--remove) remove=1 ;;
  1:--help|1:-h) echo "$usage"; exit 0 ;;
  *) echo "$usage" >&2; exit 1 ;;
esac

die() { echo "$*" >&2; exit 1; }

apps="${APPS_DIR:-$HOME/Applications}"
app="$apps/OMP Live.app"
staged="$apps/.omp-live-new"
previous="$apps/.omp-live-old"
built="$PWD/build/Release/OMP Live.app"
# omp loads every extension in this folder by itself. The variable is omp's own
agent="${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}"
extension="$agent/extensions/omp-live.js"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# APPS_DIR is for testing: then nothing is quit, started, unregistered or cleared
live=1; [ -z "$APPS_DIR" ] || live=

# Only ever touch our own file
ours() { local line; [ -f "$extension" ] && read -r line < "$extension" && [[ "$line" == "// OMP Live:"* ]]; }

quit_app() {
  [ -n "$live" ] || return 0
  # A plain quit lets it take its pill down, or macOS keeps an empty one up
  if pkill -x "OMP Live"; then
    for _ in {1..100}; do pgrep -xq "OMP Live" || break; sleep 0.1; done
    ! pgrep -xq "OMP Live" || die "OMP Live didn't quit. Quit it yourself, then run this again."
  fi
  # The old widget can linger. By path, so no other app's widget is touched
  pkill -f "OMP Live.app/Contents/PlugIns/" || true
}

# True for macOS versions and SDKs from 27.3 on
new_enough() {
  local major minor
  IFS=. read -r major minor _ <<< "$1"
  [ "${major:-0}" -gt 27 ] || { [ "${major:-0}" -eq 27 ] && [ "${minor:-0}" -ge 3 ]; }
}

find_xcode() {
  local found dev
  if ! xcodebuild -version > /dev/null 2>&1; then
    # xcode-select may point at the Command Line Tools, so look for the app and use it just for this run
    dev=
    while read -r found; do
      if [ -x "$found/Contents/Developer/usr/bin/xcodebuild" ]; then dev="$found/Contents/Developer"; break; fi
    done < <(mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' 2>/dev/null; printf '%s\n' /Applications/Xcode*.app)
    [ -n "$dev" ] || die "OMP Live needs the full Xcode, so get it from the App Store, open it once and run this again. Nothing was changed."
    export DEVELOPER_DIR="$dev"
  fi
  # Both need an admin, so they are yours to run
  dev="${DEVELOPER_DIR:-$(xcode-select -p)}"
  xcodebuild -license check > /dev/null 2>&1 \
    || die "Xcode's license isn't accepted yet, so nothing was changed. Run this again after: sudo \"$dev/usr/bin/xcodebuild\" -license"
  xcodebuild -checkFirstLaunchStatus > /dev/null 2>&1 \
    || die "Xcode hasn't finished setting up, so nothing was changed. Run this again after: sudo \"$dev/usr/bin/xcodebuild\" -runFirstLaunch"
  new_enough "$(xcrun --sdk macosx --show-sdk-version 2>/dev/null)" \
    || die "This Xcode is too old to build for macOS 27.3, so update it and run this again. Nothing was changed."
}

[ "$(id -u)" != 0 ] || die "Please run this as yourself, without sudo. Nothing was changed."
if [ "$remove" = 0 ]; then
  version=$(sw_vers -productVersion)
  new_enough "$version" || die "OMP Live needs macOS 27.3 or newer, and this Mac has $version. Nothing was changed."
  find_xcode
fi

if [ -e "$extension" ] || [ -L "$extension" ]; then
  ours || die "$extension isn't from OMP Live, so move it away first. Nothing was changed."
fi
if [ "$remove" = 0 ]; then [ -d "$agent" ] || die "Couldn't find omp's folder ($agent), so start omp once and run this again. Nothing was changed."; fi
for dir in "$agent" "$agent/extensions"; do
  [ ! -d "$dir" ] || [ -w "$dir" ] || die "Can't write to $dir. Nothing was changed."
done

# Deleting a folder needs write access to it and to every folder inside, and nothing locked.
# Better to find out now than to stop half way through
for copy in "$app" "$staged" "$previous"; do
  [ -e "$copy" ] || continue
  stuck=$(/usr/bin/find "$copy" \( -type d ! -exec test -w {} \; -o -flags +uchg,schg \) -print 2>/dev/null) && [ -z "$stuck" ] && [ -w "$apps" ] \
    || die "Can't delete or move $copy, so check its owner and permissions and that it isn't locked. Nothing was changed."
done

cleanup() {
  # Stopped half way through a swap: the old app goes back
  if [ -d "$previous" ] && [ ! -e "$app" ]; then mv "$previous" "$app"; fi
  rm -rf "$staged" "$previous" "$extension.new"
}
trap cleanup EXIT

if [ "$remove" = 1 ]; then
  rm -f "$extension" # First, so nothing starts the app again
  quit_app
  if [ -n "$live" ]; then
    for copy in "$app" "$built"; do [ ! -d "$copy" ] || "$lsregister" -u "$copy" > /dev/null 2>&1 || true; done
  fi
  rm -rf "$app" "$staged" "$previous"
  if [ -n "$live" ]; then
    rm -rf "$HOME/Library/Application Support/OMP Live"
    defaults delete dev.ascent.omplive > /dev/null 2>&1 || true
  fi
  echo "Removed."
  exit 0
fi

echo "Building OMP Live, this takes a minute..."
./build.sh || die "The build failed, the reason is above. Nothing was installed or changed."
[ -d "$built" ] || die "The build left no app behind. Nothing was installed or changed."

# Copy next to the old one first, so there is always a whole app to fall back on
mkdir -p "$apps" 2>/dev/null || die "Couldn't make the folder $apps. Nothing was changed."
cleanup
ditto "$built" "$staged" || die "Couldn't copy the app to $apps. Nothing was changed."
first=1; [ ! -d "$app" ] || first=
quit_app
[ -n "$first" ] || mv "$app" "$previous" || die "Couldn't move the old app aside. Nothing was changed."
mv "$staged" "$app" || die "Couldn't put the new app in place. Nothing was changed."
rm -rf "$previous"

# Copy next to it and move over, so omp never loads half a file
mkdir -p "$agent/extensions"
cp Extension/omp-live.js "$extension.new"
mv -f "$extension.new" "$extension"

if [ -n "$live" ]; then
  # The copy in build/ has the same id, and macOS should only know the installed one
  "$lsregister" -u "$built" > /dev/null 2>&1 || true
  rm -rf "$built"
  # Opening it normally shows the settings window, which you only want the first time
  if [ -n "$first" ]; then open "$app" || echo "Couldn't start it, so open OMP Live from $apps yourself."
  else open -g "$app" --args --quiet || echo "Couldn't start it, so open OMP Live from $apps yourself."
  fi
fi
echo "Installed. It shows up the next time you start omp (restart it if it's open)."
echo "To remove it, run: ./install.sh --remove"
