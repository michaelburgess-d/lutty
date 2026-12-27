#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Resolve LFS pointers, including the serial-cleared CC0 RAW used by parity checks.
git lfs pull --include="Samples/**"
printf '%s  %s\n' d8202545e7f4400eab7439d88254eef7a447dfab6ccd327894b5dc43e343163b Samples/Media/Sony-a7IV.ARW | shasum -a 256 --check
