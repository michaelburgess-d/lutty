#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

mkdir -p Samples/Media
photo=Samples/Media/Sony-a7IV.ARW
if [ ! -f "$photo" ]; then
    download=$(mktemp Samples/Media/sony-download.XXXXXXXX)
    trap 'rm -f "$download"' EXIT
    curl --fail --location --silent --show-error --retry 2 \
        'https://raw.pixls.us/getfile.php/6932/nice/Sony%20-%20ILCE-7M4%20-%2014bit%20%283%3A2%29.ARW' \
        --output "$download"
    printf '%s  %s\n' '73c79fd9fbd73dff89548b611aaedc3c5a7e3412ec190c23881ea8434ff2214c' "$download" \
        | shasum -a 256 --check
    mv "$download" "$photo"
fi
printf '%s  %s\n' '73c79fd9fbd73dff89548b611aaedc3c5a7e3412ec190c23881ea8434ff2214c' "$photo" \
    | shasum -a 256 --check
