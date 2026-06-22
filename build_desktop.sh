#!/bin/bash -eu

OUT_DIR="build/desktop"
mkdir -p $OUT_DIR
odin build source/main_desktop -vet -strict-style -warnings-as-errors -disallow-do -out:$OUT_DIR/game_desktop.bin
cp -R ./assets/ ./$OUT_DIR/
echo "Desktop build created in ${OUT_DIR}"