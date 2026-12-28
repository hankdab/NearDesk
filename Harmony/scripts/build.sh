#!/bin/bash
# No wrapper, package manager, signing, installation or automatic SDK updates.
set -euo pipefail
cd "$(dirname "$0")/.."
deveco="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="$deveco/sdk" JAVA_HOME="$deveco/jbr/Contents/Home" NODE_HOME="$deveco/tools/node"
export PATH="$NODE_HOME/bin:$JAVA_HOME/bin:$deveco/tools/ohpm/bin:$PATH"
export NODE_PATH="$PWD/node_modules"
export npm_config_offline=true NPM_CONFIG_OFFLINE=true
hv="$deveco/tools/hvigor"
for item in "$hv/hvigor/bin/hvigor.js" "$hv/hvigor-ohos-plugin" "$NODE_HOME/bin/node" "$DEVECO_SDK_HOME/default/openharmony/native"; do
  test -e "$item" || { echo "Missing local DevEco component: $item" >&2; exit 1; }
done
link_local() {
  if [[ ! -e "$2" && ! -L "$2" ]]; then ln -s "$1" "$2"; fi
  test -e "$2" || { echo "Broken local dependency: $2" >&2; exit 1; }
}
mkdir -p node_modules/@ohos entry/oh_modules
link_local "$hv/hvigor" node_modules/@ohos/hvigor
link_local "$hv/hvigor-ohos-plugin" node_modules/@ohos/hvigor-ohos-plugin
link_local ../src/main/cpp/types/libneardesk entry/oh_modules/libneardesk.so
exec "$NODE_HOME/bin/node" "$hv/hvigor/bin/hvigor.js" --mode module -p product=default \
  -p module=entry@default -p buildMode=debug assembleHap --no-daemon --offline
