#!/bin/bash
# Xcode 27 or later (what App Store Connect takes), the newest on this runner that is no beta.
xcode=$(ls -d /Applications/Xcode_2[7-9]*.app /Applications/Xcode_[3-9][0-9]*.app 2>/dev/null | grep -v -i beta | sort -V | tail -1)
if [ -z "$xcode" ]; then echo "::error::No Xcode 27+ on this runner:"; ls -d /Applications/Xcode*.app; exit 1; fi
sudo xcode-select -s "$xcode/Contents/Developer"
xcodebuild -version
