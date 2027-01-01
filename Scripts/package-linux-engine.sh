#!/bin/sh
# Packs the Linux engine as MANTRI for Windows ships it: the program and the
# resource bundle (court.json and the persona prompts) it cannot start without.
#
#   Scripts/package-linux-engine.sh <swift release folder> <output .tar.gz>

set -eu

release=${1:?usage: package-linux-engine.sh <release folder> <output .tar.gz>}
out=${2:?usage: package-linux-engine.sh <release folder> <output .tar.gz>}

tar -czf "$out" -C "$release" mantri-court MantriAIArmy_MantriCore.bundle
