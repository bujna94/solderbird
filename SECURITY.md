# Security

## Reporting a vulnerability

Please report security problems privately, through GitHub's
[private vulnerability reporting](https://github.com/bujna94/solderbird/security/advisories/new),
rather than in a public issue. You'll get an answer within a few days.

## What Solderbird keeps and sends

Solderbird has no servers and no accounts. Everything stays on your device
except:

| What | Where it goes | When |
|---|---|---|
| Your design and what you ask | Anthropic or OpenAI, with your own API key | Only when you use the AI (Describe, Start, Ask, Talk) |
| Your API keys | The system keychain on your device | Never sent anywhere but the provider they're for |
| The board's Gerber, drill and parts files | PCBWay | Only when you order from PCBWay |
| A problem report or part request | GitHub, as a new issue | Only when you submit it there |

Speech for Talk is recognised on the device by Apple's speech framework.
