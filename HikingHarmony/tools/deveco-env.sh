# Source from bash or zsh for this terminal only.
export DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="$DEVECO_HOME/sdk"
export JAVA_HOME="$DEVECO_HOME/jbr/Contents/Home"
export NODE_HOME="$DEVECO_HOME/tools/node"
export HDC_HOME="$DEVECO_SDK_HOME/default/openharmony/toolchains"
export HIKING_EMULATOR="$DEVECO_HOME/tools/emulator/Emulator"
export PATH="$NODE_HOME/bin:$JAVA_HOME/bin:$DEVECO_HOME/tools/ohpm/bin:$DEVECO_HOME/tools/hvigor/bin:$HDC_HOME:$DEVECO_HOME/tools/emulator:$PATH"
