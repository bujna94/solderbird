# AI evaluations

Golden design requests with deterministic graders for the AI pipeline
(Describe → plan, Start → circuit). Use them to compare models and prompt
changes on evidence instead of impressions.

Each case in `cases/` has a plain-language description, checks for the plan
(board size, layers, holes, required parts, number of questions) and checks for
the completed circuit (required nets, pins that must be connected, ERC errors,
how many support parts were added).

There are two ways to run them:

- **On the API** (`--via api`, the default when `ANTHROPIC_API_KEY` is set):
  exactly the app's code path. It **costs money**; the cost of each run is
  printed.
- **On a Claude subscription** (`--via claude-code`, the default without a
  key): headless Claude Code (`claude -p`) with the app's system prompts,
  output schema and tools, the circuit tools served over MCP by this same
  executable. It uses your plan's usage limits instead of money, and the
  printed cost is what the run would have cost on the API. Tool calls go
  through Claude Code's loop rather than the app's, so confirm prompt changes
  with an API run before a release.

```sh
swift run --package-path Tools/evals evals --via claude-code --model claude-opus-5-5   # all cases, plan + start
swift run --package-path Tools/evals evals --stage plan                                # planning only
swift run --package-path Tools/evals evals --case cm5-motor --keep /tmp/evals          # also save designs and print notes
swift run --package-path Tools/evals evals --stage revise                              # plan, then the cases' Ask Claude requests
```

Results are written to `Evals/results/` as JSON.
