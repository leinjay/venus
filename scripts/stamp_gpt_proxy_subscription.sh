#!/bin/sh
set -eu

resource_folder="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
destination="$resource_folder/GPTProxySubscription.txt"
source="$SRCROOT/VenusTools/iOS/Resources/GPTProxySubscription.txt"
mkdir -p "$resource_folder"

if [ -n "${GPT_PROXY_SUBSCRIPTION_URL:-}" ]; then
    printf '%s\n' "$GPT_PROXY_SUBSCRIPTION_URL" > "$destination"
elif [ -f "$source" ]; then
    cp "$source" "$destination"
else
    : > "$destination"
fi

custom_source="$SRCROOT/VenusTools/iOS/Resources/GPTCustomProxySubscription.txt"
custom_destination="$resource_folder/GPTCustomProxySubscription.txt"
if [ -f "$custom_source" ]; then
    cp "$custom_source" "$custom_destination"
else
    : > "$custom_destination"
fi
