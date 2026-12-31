#!/bin/zsh
# Archives Patchy Remote (iPhone and iPad) and uploads it to App Store Connect for TestFlight.
#
#   scripts/remote-testflight.sh            archive and upload
#   scripts/remote-testflight.sh number     the build number for the code as it is now
#
# The build number follows the code, as in Sarcio and Kopya: code that changed gets the next number,
# the same code the same number again. "The code" is the working tree as it stands, uncommitted
# changes included (a git tree hash made with a throwaway index, so the real one is untouched).
# CURRENT_PROJECT_VERSION in project.yml stays at 1, the last number set by hand; every archive gets
# its number on the command line. MARKETING_VERSION (1.0) still lives in project.yml.
#
# The counter is kept outside the repo, so it never dirties git:
#   ~/Library/Application Support/Patchy Remote Build/build-number   the last number given out
#   ~/Library/Application Support/Patchy Remote Build/builds         "<tree hash> <number>" lines
# It starts above 2: build 1 was uploaded by hand on 2026-12-30, and 2 was taken then too.
#
# The export runs with only the system tools on PATH: Homebrew's rsync breaks
# `xcodebuild -exportArchive` ("Copy failed"). This is the iOS app only; the Mac app's version and
# build number are Patchy UI's own (scripts/release.sh, Sparkle).

set -euo pipefail

repo="${0:A:h:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
counter_dir="$HOME/Library/Application Support/Patchy Remote Build"
counter="$counter_dir/build-number"
ledger="$counter_dir/builds"
floor=2

tree_hash() {
    local index real
    index=$(mktemp "${TMPDIR:-/tmp}/patchy-remote-index.XXXXXX")
    real=$(git -C "$repo" rev-parse --path-format=absolute --git-path index)
    /bin/cp -f "$real" "$index" 2> /dev/null || /bin/rm -f "$index"
    GIT_INDEX_FILE="$index" git -C "$repo" add -A > /dev/null
    GIT_INDEX_FILE="$index" git -C "$repo" write-tree
    /bin/rm -f "$index"
}

build_number() {
    mkdir -p -m 700 "$counter_dir"
    local key build last
    key=$(tree_hash)
    build=$(awk -v t="$key" '$1 == t { print $2; exit }' "$ledger" 2> /dev/null || true)
    if [[ -z "$build" ]]; then
        last=$floor
        [[ -f "$counter" ]] && last=$(<"$counter")
        (( last < floor )) && last=$floor
        build=$(( last + 1 ))
        print -r -- "$build" > "$counter"
        print -r -- "$key $build" >> "$ledger"
    fi
    print -r -- "$build"
}

if [[ "${1:-}" == number ]]; then
    build_number
    exit 0
fi

cd "$repo"
/usr/bin/env PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin xcodegen generate > /dev/null
build=$(build_number)
work=$(mktemp -d "${TMPDIR:-/tmp}/patchy-remote-testflight.XXXXXX")
archive="$work/PatchyRemote.xcarchive"
print "==> Patchy Remote build $build"

/usr/bin/env PATH=/usr/bin:/bin:/usr/sbin:/sbin DEVELOPER_DIR="$DEVELOPER_DIR" /usr/bin/xcodebuild archive \
    -project "Patchy UI.xcodeproj" -scheme "Patchy Remote" -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$work/dd" \
    -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$build" > "$work/archive.log" 2>&1 \
    || { tail -20 "$work/archive.log"; print -u2 "Archive failed; log: $work/archive.log"; exit 1; }

plist="$archive/Products/Applications/Patchy Remote.app/Info.plist"
built=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$plist")
[[ "$built" == "$build" ]] || { print -u2 "The archive says build $built, expected $build."; exit 1; }
print "==> archived $(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$plist") ($built), $(/usr/libexec/PlistBuddy -c "Print CFBundleDisplayName" "$plist")"

cat > "$work/export.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>LY424U3HLD</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

/usr/bin/env PATH=/usr/bin:/bin:/usr/sbin:/sbin DEVELOPER_DIR="$DEVELOPER_DIR" /usr/bin/xcodebuild -exportArchive \
    -archivePath "$archive" -exportOptionsPlist "$work/export.plist" -exportPath "$work/export" \
    -allowProvisioningUpdates > "$work/export.log" 2>&1 \
    || { tail -20 "$work/export.log"; print -u2 "Upload failed; log: $work/export.log"; exit 1; }
grep -q "Upload succeeded" "$work/export.log" || { tail -20 "$work/export.log"; exit 1; }
print "==> uploaded build $build to App Store Connect; it shows in TestFlight once processed"
/bin/rm -rf "$work/dd"
