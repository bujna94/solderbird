#!/bin/zsh
# Runs an eval case on OpenAI models with the key saved in simplePCB's
# Settings, in the background, keeping each finished design for rendering.
#   Tools/evals/openai.sh pd-stepper gpt-6-astra gpt-6.1-sol
# macOS asks once to let `security` read the key. Logs and designs go to
# Evals/compare/<model>/.
set -eu
cd "$(dirname "$0")/../.."
case=$1; shift
export OPENAI_API_KEY=$(security find-generic-password -s org.simplepcb.app.openai -a api-key -w)
evals=Tools/evals/.build/release/evals
echo "Models this key can use:"
$evals --via openai --list-models
for model in "$@"; do
    mkdir -p Evals/compare/$model
    nohup $evals --via openai --model $model --case $case --keep Evals/compare/$model > Evals/compare/$model.log 2>&1 &
    echo "started $model (log: Evals/compare/$model.log)"
done
