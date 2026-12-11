#!/bin/sh
# 出源码包
VER=$(cat VERSION.txt)
zip -qry "../DIV-${VER}-source.zip" . -x './packages/*' -x './.git/*' -x './push.py'
echo "done: ../DIV-${VER}-source.zip"
