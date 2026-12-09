#!/bin/zsh
# Runs eval cases on OpenAI models with and without the datasheet knowledge,
# four at a time, with the key saved in simplePCB's Settings.
#   Tools/evals/openai-compare.sh "pd-stepper lipo-charger" gpt-6-astra gpt-6.1-sol
# ARMS=off runs only the arm without knowledge.
# Logs and designs go to Evals/compare-knowledge/<off|on>-<model>-<case>.
set -eu
cd "$(dirname "$0")/../.."
cases=(${=1}); shift
arms=(${=ARMS:-off on})
export OPENAI_API_KEY=$(security find-generic-password -s org.simplepcb.app.openai -a api-key -w)
mkdir -p Evals/compare-knowledge
for model in "$@"; do
  for c in $cases; do
    for arm in $arms; do
      echo "$arm $model $c"
    done
  done
done | xargs -P4 -L1 zsh -c '
  arm=$0; model=$1; c=$2; dir=Evals/compare-knowledge/$arm-$model-$c; mkdir -p $dir
  if [ $arm = off ]; then export SIMPLEPCB_NO_KNOWLEDGE=1; fi
  Tools/evals/.build/release/evals --via openai --model $model --case $c --keep $dir > $dir.log 2>&1
  echo "finished $arm $model $c ($?)"'
echo ALL DONE
