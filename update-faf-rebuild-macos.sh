#!/usr/bin/env bash
#
# update-faf-rebuild-macos.sh
#
# Installs or updates RTS Core Engine (the Forged Alliance engine rebuild) and
# FAF's game code on macOS.
#
# Usage:
#   bash update-faf-rebuild-macos.sh [options]
#
# Options:
#   --install-dir DIR         Where the engine lives (default: ~/Games/rts-core-engine)
#   --engine-version TAG      Engine release tag, e.g. v0.5.5; "latest" (default) or "skip"
#   --faf-version TAG         FAF release tag, e.g. 3841; "latest" (default) or "skip"
#   --engine-repo OWNER/REPO  Default: ThomasMonkman/rts-core-engine
#   --faf-repo OWNER/REPO     Default: FAForever/fa
#   --engine-archive FILE     Use an engine package you already downloaded
#   --faf-archive FILE        Use a FAF source archive you already downloaded
#   --force                   Reinstall even when the version already matches
#   --dry-run                 Show what would happen; download and change nothing
#   --no-verify               Skip the short headless run that reads the versions back
#   -h, --help                Show this help
#
# Layout it keeps:
#   <install-dir>/RTS Core Engine.app, Play FAF.command, ...   the engine
#   <install-dir>/fa/                                          FAF's game code
#
# Leave the app in this folder rather than moving it to Applications: the engine
# only picks up the fa folder when it sits beside the app.
#
# Everyone in a multiplayer game needs the same engine version AND the same FAF
# download. Agree on both and have everyone pass the same two values, e.g.
#   --engine-version v0.5.5 --faf-version 3841
#
# Settings, replays, maps and mods live outside the install folder and are not
# touched. Close the game first.

set -euo pipefail

INSTALL_DIR="$HOME/Games/rts-core-engine"
ENGINE_VERSION="latest"
FAF_VERSION="latest"
ENGINE_REPO="ThomasMonkman/rts-core-engine"
FAF_REPO="FAForever/fa"
ENGINE_ARCHIVE=""
FAF_ARCHIVE=""
FORCE=0
DRY_RUN=0
VERIFY=1

say()  { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '3,/^$/p' "$0" | sed -e 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --install-dir)    INSTALL_DIR="${2:?--install-dir needs a value}"; shift 2 ;;
    --engine-version) ENGINE_VERSION="${2:?--engine-version needs a value}"; shift 2 ;;
    --faf-version)    FAF_VERSION="${2:?--faf-version needs a value}"; shift 2 ;;
    --engine-repo)    ENGINE_REPO="${2:?--engine-repo needs a value}"; shift 2 ;;
    --faf-repo)       FAF_REPO="${2:?--faf-repo needs a value}"; shift 2 ;;
    --engine-archive) ENGINE_ARCHIVE="${2:?--engine-archive needs a value}"; shift 2 ;;
    --faf-archive)    FAF_ARCHIVE="${2:?--faf-archive needs a value}"; shift 2 ;;
    --force)          FORCE=1; shift ;;
    --dry-run)        DRY_RUN=1; shift ;;
    --no-verify)      VERIFY=0; shift ;;
    -h|--help)        usage; exit 0 ;;
    *)                die "Unknown option: $1 (try --help)" ;;
  esac
done

# ---------------------------------------------------------------- this platform

if [ "$(uname -s)" != "Darwin" ] && [ -z "${FAF_UPDATER_SKIP_OS_CHECK:-}" ]; then
  die "This script is for macOS. Use the Linux or Windows one instead."
fi
for tool in curl tar awk sed grep; do
  command -v "$tool" >/dev/null 2>&1 || die "Missing required tool: $tool"
done

ASSET_SUFFIX="-macos.zip"            # which release download is ours (one build for Intel and Apple silicon)
ENGINE_MARK="RTS Core Engine.app"    # what marks a folder as an engine install
ENGINE_BIN="$INSTALL_DIR/RTS Core Engine.app/Contents/MacOS/rts-core-engine"
LAUNCHER="Play FAF.command"
FA_DIR="$INSTALL_DIR/fa"
STAGE="$INSTALL_DIR/.update-tmp"

# ---------------------------------------------------------------- helpers

api() {
  curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: faf-rebuild-updater" "$1"
}

# release_json REPO VERSION: the GitHub release as JSON ("latest" or a tag).
release_json() {
  local repo="$1" version="$2" base="https://api.github.com/repos/$1/releases" json
  if [ "$version" = "latest" ]; then
    json="$(api "$base/latest")" || die "Could not read the latest release of $repo from GitHub."
  else
    json="$(api "$base/tags/$version" 2>/dev/null)" \
      || json="$(api "$base/tags/v$version" 2>/dev/null)" \
      || die "Could not read release '$version' of $repo from GitHub."
  fi
  printf '%s\n' "$json"
}

# Reads release JSON on stdin, pretty-printed or all on one line (GitHub sends
# either); prints the fields we use, one '"key":value' per line, in order.
json_tokens() {
  grep -oE '"(tag_name|digest|browser_download_url)":[[:space:]]*("[^"]*"|null)' || true
}

# Reads release JSON on stdin; prints its tag.
json_tag() {
  json_tokens | awk -F'"' '$2 == "tag_name" && !seen { print $4; seen = 1 }'
}

# Reads release JSON on stdin; prints "URL<TAB>SHA256" of the download ending in SUFFIX.
# Each download's digest comes just before its URL.
json_asset() {
  json_tokens | awk -F'"' -v suffix="$1" '
    $2 == "digest" { digest = ($4 ~ /^sha256:/) ? substr($4, 8) : "" }
    $2 == "browser_download_url" {
      url = $4
      if (!found && length(url) >= length(suffix) && substr(url, length(url) - length(suffix) + 1) == suffix) {
        print url "\t" digest
        found = 1
      }
      digest = ""
    }'
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  fi
}

download() {
  curl -fL --retry 3 --progress-bar -o "$2" "$1" || die "Download failed: $1"
}

unpack() {
  mkdir -p "$2"
  case "$1" in
    *.tar.gz|*.tgz) tar -xzf "$1" -C "$2" ;;
    *.zip)
      # ditto is macOS's own unzipper and keeps app bundles intact.
      if command -v ditto >/dev/null 2>&1; then
        ditto -x -k "$1" "$2"
      else
        command -v unzip >/dev/null 2>&1 || die "Need 'ditto' or 'unzip' to unpack $1"
        unzip -q "$1" -d "$2"
      fi ;;
    *) die "Don't know how to unpack $1" ;;
  esac
}

# Release archives hold one wrapper folder: step into it.
package_root() {
  local dir="$1" count=0 only="" entry
  for entry in "$dir"/* "$dir"/.[!.]*; do
    [ -e "$entry" ] || continue
    if [ "$(basename "$entry")" = "__MACOSX" ]; then continue; fi
    count=$((count + 1))
    only="$entry"
  done
  if [ "$count" -eq 1 ] && [ -d "$only" ] && [ "${only%.app}" = "$only" ]; then
    printf '%s\n' "$only"
  else
    printf '%s\n' "$dir"
  fi
}

same_version() { [ "${1#v}" = "${2#v}" ]; }

installed_engine() {
  if [ -f "$INSTALL_DIR/.engine-version" ]; then
    head -n 1 "$INSTALL_DIR/.engine-version" | tr -d '[:space:]'
  elif [ -x "$ENGINE_BIN" ]; then
    "$ENGINE_BIN" --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true
  fi
}

installed_faf() {
  if [ -f "$FA_DIR/lua/version.lua" ]; then
    sed -n 's/^[[:space:]]*local Version = "\([^"]*\)".*/\1/p' "$FA_DIR/lua/version.lua" | head -n 1
  fi
}

# ---------------------------------------------------------------- checks

say "Install folder: $INSTALL_DIR"
if [ -d "$INSTALL_DIR" ] && [ -n "$(ls -A "$INSTALL_DIR" 2>/dev/null)" ] && [ ! -e "$INSTALL_DIR/$ENGINE_MARK" ]; then
  die "$INSTALL_DIR is not empty and has no '$ENGINE_MARK' in it. Give --install-dir an empty folder or the engine's own folder."
fi
if command -v pgrep >/dev/null 2>&1 && pgrep -x rts-core-engine >/dev/null 2>&1; then
  if [ "$DRY_RUN" -eq 1 ]; then
    note "The game is running: a real run stops here until it is closed."
  else
    die "The game is running. Close it, then run this again."
  fi
fi

# ---------------------------------------------------------------- plan: engine

DO_ENGINE=0
ENGINE_TAG=""
ENGINE_URL=""
ENGINE_SHA=""
INSTALLED_ENGINE="$(installed_engine)"
if [ "$ENGINE_VERSION" = "skip" ]; then
  say "Engine: left alone (--engine-version skip)"
else
  if [ -n "$ENGINE_ARCHIVE" ]; then
    [ -f "$ENGINE_ARCHIVE" ] || die "Engine archive not found: $ENGINE_ARCHIVE"
    ENGINE_TAG="$(basename "$ENGINE_ARCHIVE" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
    if [ -n "$ENGINE_TAG" ]; then ENGINE_TAG="v$ENGINE_TAG"; else ENGINE_TAG="local"; fi
  else
    ENGINE_JSON="$(release_json "$ENGINE_REPO" "$ENGINE_VERSION")"
    ENGINE_TAG="$(printf '%s\n' "$ENGINE_JSON" | json_tag)"
    [ -n "$ENGINE_TAG" ] || die "Could not read the engine release's tag from GitHub's answer."
    ASSET="$(printf '%s\n' "$ENGINE_JSON" | json_asset "$ASSET_SUFFIX")"
    [ -n "$ASSET" ] || die "Release $ENGINE_TAG of $ENGINE_REPO has no '$ASSET_SUFFIX' download (the macOS build is sometimes added later). Try an older one with --engine-version."
    ENGINE_URL="${ASSET%%$'\t'*}"
    ENGINE_SHA="${ASSET#*$'\t'}"
  fi
  if [ "$FORCE" -eq 0 ] && [ -n "$INSTALLED_ENGINE" ] && same_version "$INSTALLED_ENGINE" "$ENGINE_TAG"; then
    say "Engine: already $ENGINE_TAG, nothing to do"
  else
    DO_ENGINE=1
    say "Engine: ${INSTALLED_ENGINE:-not installed} -> $ENGINE_TAG"
    note "from ${ENGINE_ARCHIVE:-$ENGINE_URL}"
  fi
fi

# ---------------------------------------------------------------- plan: FAF's game code

DO_FAF=0
FAF_TAG=""
FAF_URL=""
INSTALLED_FAF="$(installed_faf)"
if [ "$FAF_VERSION" = "skip" ]; then
  say "FAF code: left alone (--faf-version skip)"
elif [ -e "$FA_DIR/.git" ]; then
  say "FAF code: $FA_DIR is a git checkout, left alone (update it with git)"
else
  if [ -e "$FA_DIR" ] && [ -z "$INSTALLED_FAF" ] && [ ! -f "$FA_DIR/init_faf.lua" ]; then
    die "$FA_DIR exists but does not look like FAF's game code. Move it away first."
  fi
  if [ -n "$FAF_ARCHIVE" ]; then
    [ -f "$FAF_ARCHIVE" ] || die "FAF archive not found: $FAF_ARCHIVE"
    FAF_TAG="$(basename "$FAF_ARCHIVE" | grep -Eo '[0-9]{3,}' | head -n 1 || true)"
    FAF_TAG="${FAF_TAG:-local}"
  else
    FAF_TAG="$FAF_VERSION"
    if [ "$FAF_TAG" = "latest" ]; then
      FAF_TAG="$(release_json "$FAF_REPO" latest | json_tag)"
      [ -n "$FAF_TAG" ] || die "Could not read the latest FAF release's tag from GitHub's answer."
    fi
    FAF_URL="https://github.com/$FAF_REPO/archive/refs/tags/$FAF_TAG.tar.gz"
  fi
  if [ "$FORCE" -eq 0 ] && [ -n "$INSTALLED_FAF" ] && same_version "$INSTALLED_FAF" "$FAF_TAG"; then
    say "FAF code: already $FAF_TAG, nothing to do"
  else
    DO_FAF=1
    say "FAF code: ${INSTALLED_FAF:-not installed} -> $FAF_TAG"
    note "from ${FAF_ARCHIVE:-$FAF_URL}"
  fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
  say "Dry run: nothing was downloaded or changed."
  exit 0
fi

# ---------------------------------------------------------------- download, unpack, swap in

if [ "$DO_ENGINE" -eq 1 ] || [ "$DO_FAF" -eq 1 ]; then
  mkdir -p "$INSTALL_DIR"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  trap 'rm -rf "$STAGE"' EXIT

  # Everything is downloaded and unpacked before the install is touched.
  if [ "$DO_ENGINE" -eq 1 ]; then
    archive="$ENGINE_ARCHIVE"
    if [ -z "$archive" ]; then
      archive="$STAGE/engine.zip"
      say "Downloading engine $ENGINE_TAG"
      download "$ENGINE_URL" "$archive"
      got="$(sha256_of "$archive")"
      if [ -n "$ENGINE_SHA" ] && [ -n "$got" ]; then
        [ "$got" = "$ENGINE_SHA" ] || die "Engine download is corrupt: SHA-256 is $got, GitHub says $ENGINE_SHA."
        note "Checksum matches GitHub"
      else
        note "No checksum to compare (none listed, or no sha256sum here): not checked"
      fi
    fi
    say "Unpacking engine"
    unpack "$archive" "$STAGE/engine"
    ENGINE_ROOT="$(package_root "$STAGE/engine")"
    [ -e "$ENGINE_ROOT/$ENGINE_MARK" ] || die "The engine package has no '$ENGINE_MARK' in it."
  fi
  if [ "$DO_FAF" -eq 1 ]; then
    archive="$FAF_ARCHIVE"
    if [ -z "$archive" ]; then
      archive="$STAGE/fa.tar.gz"
      say "Downloading FAF code $FAF_TAG (several hundred MB)"
      download "$FAF_URL" "$archive"
    fi
    say "Unpacking FAF code (thousands of files, give it a minute)"
    unpack "$archive" "$STAGE/fa"
    FAF_ROOT="$(package_root "$STAGE/fa")"
    [ -f "$FAF_ROOT/init_faf.lua" ] || die "The FAF archive has no init_faf.lua in it: is it a FAForever/fa release?"
  fi

  if [ "$DO_ENGINE" -eq 1 ]; then
    say "Installing engine"
    for item in "$ENGINE_ROOT"/* "$ENGINE_ROOT"/.[!.]*; do
      [ -e "$item" ] || continue
      name="$(basename "$item")"
      case "$name" in
        # Folders the engine reads from beside itself: never replaced here.
        fa|FAForever|"Supreme Commander Forged Alliance"|__MACOSX) continue ;;
      esac
      rm -rf "${INSTALL_DIR:?}/$name"
      mv "$item" "$INSTALL_DIR/$name"
    done
    printf '%s\n' "$ENGINE_TAG" > "$INSTALL_DIR/.engine-version"
    # The app isn't notarised by Apple: clear the download flag so it opens (as its README says to).
    if command -v xattr >/dev/null 2>&1; then
      xattr -dr com.apple.quarantine "$INSTALL_DIR/$ENGINE_MARK" 2>/dev/null || true
    fi
  fi
  if [ "$DO_FAF" -eq 1 ]; then
    say "Installing FAF code"
    if [ -e "$FA_DIR" ]; then mv "$FA_DIR" "$STAGE/fa-old"; fi
    if ! mv "$FAF_ROOT" "$FA_DIR"; then
      if [ -e "$STAGE/fa-old" ]; then mv "$STAGE/fa-old" "$FA_DIR"; fi
      die "Could not move the new FAF code into place; the old one was put back."
    fi
  fi

  rm -rf "$STAGE"
  trap - EXIT
fi

# ---------------------------------------------------------------- read the versions back

if [ "$VERIFY" -eq 1 ] && [ -x "$ENGINE_BIN" ]; then
  say "Checking what the game now runs (a few seconds)"
  log="$(mktemp "${TMPDIR:-/tmp}/faf-updater-XXXXXX")"
  "$ENGINE_BIN" --game-type faf --headless --ticks 1 --log "$log" >/dev/null 2>&1 &
  pid=$!
  waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 180 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; fi
  code=0
  wait "$pid" 2>/dev/null || code=$?
  line="$(sed -n 's/.*game code hashed build=\(.*\) ms=.*/\1/p' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$line" ]; then
    say "You are running: $line"
    note "Everyone in a game needs this exact line. Compare it with your friends."
  elif [ "$code" -eq 2 ]; then
    note "The engine could not find Forged Alliance. Start '$LAUNCHER' once and pick the folder when asked."
  else
    note "Could not read the versions back (exit code $code). Start the game to check."
  fi
  rm -f "$log"
fi

say "Done."
