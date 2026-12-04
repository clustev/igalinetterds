#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 /path/to/iGalinette RDS.app" >&2
  exit 2
fi

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="$1"
CONTENTS_DIR="$APP_BUNDLE/Contents"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
TOOLS_DIR="$RESOURCES_DIR/Tools"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
PYTHON_ENV="$PROJECT_DIR/.tools/venv"
PYINSTALLER="$PYTHON_ENV/bin/pyinstaller"
BRIDGE_SCRIPT="$RESOURCES_DIR/rds_bridge.py"

if [[ ! -x "$PYINSTALLER" ]]; then
  echo "Missing build-time PyInstaller. Run setup-dev-tools.sh first." >&2
  exit 1
fi
if [[ ! -f "$BRIDGE_SCRIPT" ]]; then
  echo "Missing SwiftPM resource: $BRIDGE_SCRIPT" >&2
  exit 1
fi

FREERDP_PREFIX="$(brew --prefix freerdp 2>/dev/null || true)"
if [[ -z "$FREERDP_PREFIX" || ! -d "$FREERDP_PREFIX" ]]; then
  echo "FreeRDP is not installed in the build environment. Install it before packaging." >&2
  exit 1
fi
PATCHED_FREERDP_EXECUTABLE="${RDS_PATCHED_FREERDP_EXECUTABLE:-}"
FREERDP_CLIENT=""
if [[ -n "$PATCHED_FREERDP_EXECUTABLE" ]]; then
  if [[ ! -x "$PATCHED_FREERDP_EXECUTABLE" ]]; then
    echo "Patched FreeRDP SDL3 client was not found: $PATCHED_FREERDP_EXECUTABLE" >&2
    exit 1
  fi
  FREERDP_CLIENT="$PATCHED_FREERDP_EXECUTABLE"
else
  for candidate in "$FREERDP_PREFIX/bin/sdl-freerdp3" "$FREERDP_PREFIX/bin/sdl-freerdp"; do
    if [[ -x "$candidate" ]]; then FREERDP_CLIENT="$candidate"; break; fi
  done
fi
if [[ -z "$FREERDP_CLIENT" ]]; then
  echo "FreeRDP SDL client was not found in $FREERDP_PREFIX/bin." >&2
  exit 1
fi
FREERDP_VERSION="$(/usr/bin/python3 -c 'import os,sys; print(os.path.basename(os.path.realpath(sys.argv[1])))' "$FREERDP_PREFIX")"
if [[ ! "$FREERDP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Could not determine the bundled FreeRDP version from $FREERDP_PREFIX." >&2
  exit 1
fi
if ! /usr/bin/python3 - "$FREERDP_VERSION" <<'PY'
import sys
version = tuple(int(part) for part in sys.argv[1].split("."))
sys.exit(0 if version >= (3, 32, 0) else 1)
PY
then
  echo "FreeRDP $FREERDP_VERSION is too old; version 3.32.0 or newer is required." >&2
  exit 1
fi

mkdir -p "$TOOLS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR/licenses"
rm -rf "$TOOLS_DIR/rds_bridge" "$TOOLS_DIR/freerdp3"
printf '%s\n' "$FREERDP_VERSION" > "$TOOLS_DIR/freerdp-version.txt"
export PYINSTALLER_CONFIG_DIR="$PROJECT_DIR/.build/pyinstaller-config"
"$PYINSTALLER" --clean --noconfirm --onedir --name rds_bridge \
  --distpath "$TOOLS_DIR" --workpath "$PROJECT_DIR/.build/pyinstaller" \
  --specpath "$PROJECT_DIR/.build/pyinstaller" \
  --hidden-import=impacket.dcerpc.v5.tsts \
  --hidden-import=impacket.dcerpc.v5.dcom.wmi \
  --hidden-import=impacket.dcerpc.v5.dcomrt \
  --hidden-import=impacket.ldap.ldap \
  --hidden-import=impacket.smbconnection \
  --hidden-import=Cryptodome.Cipher.ARC4 \
  "$BRIDGE_SCRIPT"

cp -L "$FREERDP_CLIENT" "$TOOLS_DIR/sdl-freerdp3"
chmod 755 "$TOOLS_DIR/sdl-freerdp3"
if [[ -d "$FREERDP_PREFIX/lib/freerdp3" ]]; then
  cp -R "$FREERDP_PREFIX/lib/freerdp3" "$TOOLS_DIR/freerdp3"
fi

PATCHED_FREERDP_CLIENT="${RDS_PATCHED_FREERDP_CLIENT_LIBRARY:-}"
PATCHED_FREERDP_BUNDLE_PATH="$FRAMEWORKS_DIR/libfreerdp-client3.3.34.0.dylib"
PATCHED_WINPR="${RDS_PATCHED_WINPR_LIBRARY:-}"
PATCHED_WINPR_BUNDLE_PATH="$FRAMEWORKS_DIR/libwinpr3.3.34.0.dylib"
if [[ -n "$PATCHED_FREERDP_CLIENT" ]]; then
  if [[ "$FREERDP_VERSION" != "3.34.0" ]]; then
    echo "The clipboard patch is built for FreeRDP 3.34.0; found $FREERDP_VERSION." >&2
    exit 1
  fi
  if [[ -z "$PATCHED_WINPR" || ! -f "$PATCHED_WINPR" ]]; then
    echo "The patched FreeRDP client requires its matching patched WinPR library." >&2
    exit 1
  fi
  if [[ ! -f "$PATCHED_FREERDP_CLIENT" ]]; then
    echo "Patched FreeRDP client library was not found: $PATCHED_FREERDP_CLIENT" >&2
    exit 1
  fi
  cp -L "$PATCHED_WINPR" "$PATCHED_WINPR_BUNDLE_PATH"
  /usr/bin/install_name_tool -id '@rpath/libwinpr3.3.34.0.dylib' "$PATCHED_WINPR_BUNDLE_PATH"
  cp -L "$PATCHED_FREERDP_CLIENT" "$PATCHED_FREERDP_BUNDLE_PATH"
  /usr/bin/install_name_tool -id '@rpath/libfreerdp-client3.3.34.0.dylib' "$PATCHED_FREERDP_BUNDLE_PATH"
  /usr/bin/install_name_tool -change '@rpath/libfreerdp3.3.dylib' \
    '@rpath/libfreerdp3.3.34.0.dylib' "$PATCHED_FREERDP_BUNDLE_PATH"
  /usr/bin/install_name_tool -change '@rpath/libwinpr3.3.dylib' \
    '@rpath/libwinpr3.3.34.0.dylib' "$PATCHED_FREERDP_BUNDLE_PATH"
  /usr/bin/install_name_tool -add_rpath '@loader_path' "$PATCHED_FREERDP_BUNDLE_PATH" 2>/dev/null || true
fi

if [[ -n "$PATCHED_FREERDP_EXECUTABLE" && "$FREERDP_VERSION" != "3.34.0" ]]; then
  echo "The Metal-resize client is built for FreeRDP 3.34.0; found $FREERDP_VERSION." >&2
  exit 1
fi

# Resolve Homebrew libraries into the app's Frameworks directory and rewrite
# Mach-O load paths so the packaged client never reaches back into Homebrew.
BUNDLED_FORMULAS=()

resolve_dependency() {
  local target="$1"
  local dependency="$2"
  local candidate rpath expanded leaf
  local -a candidates=()
  leaf="${dependency##*/}"

  if [[ "$dependency" == /* ]]; then candidates+=("$dependency"); fi
  if [[ "$dependency" == @loader_path/* ]]; then
    candidates+=("$(dirname "$target")/${dependency#@loader_path/}")
  fi
  if [[ "$dependency" == @executable_path/* ]]; then
    candidates+=("$TOOLS_DIR/${dependency#@executable_path/}")
  fi
  if [[ "$dependency" == @rpath/* ]]; then
    while IFS= read -r rpath; do
      [[ -n "$rpath" ]] || continue
      if [[ "$rpath" == @loader_path* ]]; then
        expanded="$(dirname "$target")${rpath#@loader_path}"
      elif [[ "$rpath" == @executable_path* ]]; then
        expanded="$TOOLS_DIR${rpath#@executable_path}"
      else
        expanded="$rpath"
      fi
      candidates+=("$expanded/${dependency#@rpath/}")
    done < <(/usr/bin/otool -l "$target" | /usr/bin/awk '/cmd LC_RPATH/{getline; getline; print $2}')
  fi

  for candidate in ${candidates[*]:-}; do
    if [[ -e "$candidate" ]]; then
      /usr/bin/python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$candidate"
      return 0
    fi
  done

  # Homebrew sometimes records @rpath entries whose original formula path has
  # changed; locate that named library inside the active Homebrew prefix.
  candidate="$(find -L /opt/homebrew/opt -name "$leaf" -print -quit 2>/dev/null || true)"
  if [[ -n "$candidate" ]]; then
    /usr/bin/python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$candidate"
    return 0
  fi
  return 1
}

rewrite_binary() {
  local target="$1"
  local dep resolved leaf bundled
  local -a dependencies=()
  while IFS= read -r dep; do
    [[ -n "$dep" ]] && dependencies+=("$dep")
  done < <(/usr/bin/otool -L "$target" | /usr/bin/awk 'NR > 1 {print $1}')

  for dep in ${dependencies[*]:-}; do
    case "$dep" in
      /System/Library/*|/usr/lib/*) continue ;;
    esac
    if ! resolved="$(resolve_dependency "$target" "$dep")"; then
      echo "Could not bundle dependency $dep required by $target" >&2
      return 1
    fi
    case "$resolved" in
      /System/Library/*|/usr/lib/*) continue ;;
    esac
    leaf="$(basename "$resolved")"
    bundled="$FRAMEWORKS_DIR/$leaf"
    if [[ "$resolved" == /opt/homebrew/Cellar/* ]]; then
      formula_version="${resolved#/opt/homebrew/Cellar/}"
      formula="${formula_version%%/*}"
      formula_version="${formula_version#*/}"
      formula_version="${formula_version%%/*}"
      formula_key="$formula|$formula_version"
      formula_seen=0
      for existing_formula in ${BUNDLED_FORMULAS[*]:-}; do
        if [[ "$existing_formula" == "$formula_key" ]]; then formula_seen=1; break; fi
      done
      if [[ "$formula_seen" == 0 ]]; then BUNDLED_FORMULAS+=("$formula_key"); fi
    fi
    if [[ ! -e "$bundled" ]]; then
      cp -L "$resolved" "$bundled"
      chmod 644 "$bundled"
      QUEUE+=("$bundled")
    fi
    /usr/bin/install_name_tool -change "$dep" "@rpath/$leaf" "$target" 2>/dev/null
  done

  # Discard Homebrew and source-machine search paths after resolving all
  # dependencies. The final @rpath entries resolve only inside this app.
  while IFS= read -r rpath; do
    [[ -n "$rpath" ]] || continue
    case "$rpath" in
      /System/Library/*|/usr/lib/*) continue ;;
      *) /usr/bin/install_name_tool -delete_rpath "$rpath" "$target" 2>/dev/null || true ;;
    esac
  done < <(/usr/bin/otool -l "$target" | /usr/bin/awk '/cmd LC_RPATH/{getline; getline; print $2}')

  if [[ "$target" == "$FRAMEWORKS_DIR/"* ]]; then
    /usr/bin/install_name_tool -add_rpath '@loader_path' "$target" 2>/dev/null || true
    if /usr/bin/otool -D "$target" >/dev/null 2>&1; then
      /usr/bin/install_name_tool -id "@rpath/$(basename "$target")" "$target" 2>/dev/null || true
    fi
  elif [[ "$target" == "$TOOLS_DIR/freerdp3/"* ]]; then
    /usr/bin/install_name_tool -add_rpath '@loader_path/../../../Frameworks' "$target" 2>/dev/null || true
    /usr/bin/install_name_tool -id "@rpath/$(basename "$target")" "$target" 2>/dev/null || true
  else
    /usr/bin/install_name_tool -add_rpath '@loader_path/../../Frameworks' "$target" 2>/dev/null || true
  fi
}

QUEUE=("$TOOLS_DIR/sdl-freerdp3")
if [[ -n "$PATCHED_FREERDP_CLIENT" ]]; then
  QUEUE+=("$PATCHED_WINPR_BUNDLE_PATH")
  QUEUE+=("$PATCHED_FREERDP_BUNDLE_PATH")
fi
if [[ -d "$TOOLS_DIR/freerdp3" ]]; then
  while IFS= read -r plugin; do QUEUE+=("$plugin"); done < <(find "$TOOLS_DIR/freerdp3" -type f -name '*.dylib' -print)
fi
index=0
while (( index < ${#QUEUE[@]} )); do
  rewrite_binary "${QUEUE[$index]}"
  ((index += 1))
done

LICENSE_DIR="$RESOURCES_DIR/licenses"
for license_file in "$FREERDP_PREFIX"/LICENSE "$FREERDP_PREFIX"/COPYING "$FREERDP_PREFIX"/share/doc/freerdp/LICENSE; do
  if [[ -f "$license_file" ]]; then cp "$license_file" "$LICENSE_DIR/FreeRDP-$(basename "$license_file")"; fi
done
for formula_key in ${BUNDLED_FORMULAS[*]:-}; do
  formula="${formula_key%%|*}"
  version="${formula_key#*|}"
  formula_dir="/opt/homebrew/Cellar/$formula/$version"
  while IFS= read -r license_file; do
    destination="$LICENSE_DIR/Homebrew/$formula-$(basename "$license_file")"
    mkdir -p "$(dirname "$destination")"
    cp "$license_file" "$destination"
  done < <(find "$formula_dir" -maxdepth 6 -type f \
    \( -iname 'license*' -o -iname 'copying*' -o -iname 'notice*' \) -print 2>/dev/null)
done
PYTHON_LICENSE="$(find /opt/homebrew/Cellar/python@3.14 -path '*/Python.framework/Versions/*/lib/python*/LICENSE.txt' -print -quit 2>/dev/null || true)"
if [[ -n "$PYTHON_LICENSE" ]]; then cp "$PYTHON_LICENSE" "$LICENSE_DIR/Python-LICENSE.txt"; fi
find "$PYTHON_ENV/lib" -path '*/site-packages/*.dist-info/*' -type f \
  \( -path '*/licenses/*' -o -iname 'license*' -o -iname 'copying*' \) \
  -print 2>/dev/null | while IFS= read -r license_file; do
  relative="${license_file#"$PYTHON_ENV/lib"/}"
  mkdir -p "$LICENSE_DIR/Python/$(dirname "$relative")"
  cp "$license_file" "$LICENSE_DIR/Python/$relative"
done

# Do not leave a script that could make the packaged app fall back to a
# separately installed Python runtime.
rm -f "$BRIDGE_SCRIPT"
