# axctl

A skill that teaches Claude to read and operate native macOS app windows with `axctl`, an open source command line tool. It uses accessibility text instead of screenshots.

## Setup

This plugin contains instructions only. Install the `axctl` command with the [README steps](https://github.com/rockaneroll/axctl#install) on macOS 12 or later, and give your terminal Accessibility permission.

## Try it

- Use axctl to list the open Finder windows and tell me what each one shows.
- Use axctl to read the front TextEdit document and summarize it.
- Use axctl to paste a short note into TextEdit. Show me a dry run first.

## What it does

- Reads the text of app windows you ask about, which can include personal information.
- Presses controls and pastes through Edit > Paste, and stops if the target is unclear.
- Makes no network requests. Saves the clipboard to a file only with `axctl clipboard save`.
- Claude sees the text it prints. The plugin has no hooks, MCP server or scripts.

## Privacy

See the [Privacy](https://github.com/rockaneroll/axctl#privacy) section of the project README.

## Support

[GitHub Issues](https://github.com/rockaneroll/axctl/issues). MIT license.
