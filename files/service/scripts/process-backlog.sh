#!/bin/bash -eu
set -o pipefail
shopt -s inherit_errexit

cd /usr/odk
/usr/local/bin/node lib/bin/process-backlog.js
