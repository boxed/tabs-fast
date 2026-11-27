#!/bin/sh
set -e
cd "$(dirname "$0")"

BTC=vendor/BTC-ISMIR19
BTC_COMMIT=2682317be668032e6e4b269ded36adaa2ad57df0
if [ ! -d "$BTC" ]; then
    git clone -q https://github.com/jayg996/BTC-ISMIR19.git "$BTC"
    git -C "$BTC" checkout -q "$BTC_COMMIT"
fi

APP=build/TabsFast.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/analyzer/btc/utils"
cp Info.plist "$APP/Contents/"
cp icon/AppIcon.icns "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/TabsFast" Sources/main.swift

# The analyzer plus the parts of BTC needed for inference with the large-vocabulary model.
cp analyzer/analyze.py "$APP/Contents/Resources/analyzer/"
cp "$BTC/LICENSE" "$BTC/btc_model.py" "$BTC/run_config.yaml" "$BTC/test/btc_model_large_voca.pt" "$APP/Contents/Resources/analyzer/btc/"
cp "$BTC/utils/__init__.py" "$BTC/utils/hparams.py" "$BTC/utils/transformer_modules.py" "$APP/Contents/Resources/analyzer/btc/utils/"

codesign --force --sign - "$APP"
echo "Built $APP"
