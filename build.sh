#!/bin/sh
# 本地构建（需要 macOS + Theos）
export THEOS=${THEOS:-$HOME/theos}
make clean package FINALPACKAGE=1
