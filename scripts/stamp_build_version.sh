#!/bin/sh
set -eu

case "${CONFIGURATION}" in
    Release) suffix=r ;;
    Debug) suffix=d ;;
    *) echo "Unsupported configuration for build version: ${CONFIGURATION}" >&2; exit 1 ;;
esac

version="$(TZ=Asia/Shanghai /bin/date '+%Y%m%d.%H%M').$suffix"
path="${SCRIPT_OUTPUT_FILE_0}"
/bin/mkdir -p "$(/usr/bin/dirname "$path")"
/bin/cat > "$path" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Version</key><string>$version</string></dict></plist>
PLIST
