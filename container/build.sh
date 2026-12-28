#!/bin/bash
# Builds the combined app. Usage: build.sh device|sim   -> out/<kind>/LiveContainer.app
set -eo pipefail
KIND=$1; ARCH=arm64; ROOT=$(cd "$(dirname "$0")/.." && pwd); cd "$ROOT"
if [ "$KIND" = device ]; then T=aarch64-apple-ios; SDK=iphoneos; PROFILE=release; FLAG=--release
else [ "$(uname -m)" = arm64 ] && T=aarch64-apple-ios-sim || { T=x86_64-apple-ios; ARCH=x86_64; }; SDK=iphonesimulator; PROFILE=debug; FLAG=; fi

if [ ! -d lc ]; then
  git clone -q https://github.com/LiveContainer/LiveContainer lc
  git -C lc checkout -q "$(cat container/COMMIT)"
  git -C lc submodule update -q --init --recursive
  python3 container/patch.py lc
fi

rustup target add $T
(cd core && IPHONEOS_DEPLOYMENT_TARGET=18.0 cargo rustc --locked $FLAG --lib --crate-type staticlib --target $T)
mkdir -p App/build && cp core/target/$T/$PROFILE/libevergreen_core.a App/build/

DD="$ROOT/dd-$KIND"
(cd App && xcodegen generate && xcodebuild -project Evergreen.xcodeproj -scheme ShadowAddOn -configuration Release \
  -sdk $SDK -derivedDataPath "$DD/shadow" ARCHS=$ARCH ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build)
xcodebuild -project lc/LiveContainer.xcodeproj -scheme LiveContainer -configuration Release \
  -sdk $SDK -derivedDataPath "$DD/lc" ARCHS=$ARCH ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build

APP="out/$KIND/LiveContainer.app"; rm -rf "out/$KIND"; mkdir -p "out/$KIND"
cp -R "$DD/lc/Build/Products/Release-$SDK/LiveContainer.app" "$APP"
FW="$DD/shadow/Build/Products/Release-$SDK/ShadowAddOn.framework"
cp -R "$FW" "$APP/Frameworks/"
rm -rf "$APP/Frameworks/ShadowAddOn.framework/"{Headers,Modules} "$APP/Frameworks/SideStoreSupport.framework"
# Shortcuts reads actions from the main app, so Shadow's "Refresh All Apps" is listed there.
[ -d "$APP/Metadata.appintents" ] || cp -R "$FW/Metadata.appintents" "$APP/"
ls "$APP" "$APP/Frameworks" "$APP/PlugIns"
