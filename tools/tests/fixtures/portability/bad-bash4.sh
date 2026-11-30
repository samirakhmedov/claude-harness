#!/usr/bin/env bash
set -euo pipefail
declare -A table
mapfile -t lines < "$0"
readarray -t lines < "$0"
v=Abc; echo "${v,,}"
v=Abc; echo "${v^^}"
