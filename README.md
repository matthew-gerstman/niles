# Niles

Niles lets agents read Apple Home and propose changes to rooms, devices, scenes and automations. You review each request in Niles. Apple Home runs saved automations after Niles quits.

## Mac

1. Open Niles, grant Home access and click the bow tie in the menu bar.
2. Choose **Copy Agent Prompt** and paste it into a shell-capable agent on this Mac. The prompt points to the [bundled skill](SKILL.md).
3. Review a request inline or choose **Approve All…** to select several. Requests that arrive during review stay pending.

While Niles is open, any native process on this Mac can read your home, propose changes or withdraw a pending request by ID. Browser requests are blocked. The bundled command can reopen Niles after you quit. Use Apple Home for live controls and running scenes.

## iPhone

[Join the iPhone beta on TestFlight](https://testflight.apple.com/join/tJcPZYMv). Open Niles, allow local serving and keep the app in the foreground. On a trusted local network, give your agent the [iPhone skill](skills/niles-ios/SKILL.md) and use **Copy Prompt** under **Pairing**. Revoke access under **Paired Agents**.

Review requests in the iPhone queue. Running a scene or setting a device value takes effect when you approve it.

## Recovery

A batch stops at the first failure. Check activity for completed steps before trying again. On Mac, open **Recent Activity** to review an undo where available. A private configuration export can help restore room assignments. It cannot restore deleted devices or pairing.

## Development

See [AGENTS.md](AGENTS.md) for build commands, signing and sample-home verification.

## License

Niles is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may freely fork, modify, use, and redistribute it for any noncommercial purpose — including distributing it free of charge through the App Store. You may not sell it. See [LICENSE](LICENSE) for the full terms.
