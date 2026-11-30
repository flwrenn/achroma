#!/bin/sh
# Rewrites every Swift file in place with swift format, using .swift-format.
set -eu

cd "$(dirname "$0")/.."
swift format format --in-place --recursive --parallel Package.swift Sources Tests scripts
