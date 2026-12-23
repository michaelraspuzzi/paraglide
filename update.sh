#!/bin/zsh
# Builds what is in this folder, swaps it in and opens it. Permissions stay.
exec "$(dirname "$0")/install.sh"
