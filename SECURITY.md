# Security

Prefill reads text from other apps and the screen, so bugs that leak data matter.

Report vulnerabilities privately through GitHub's **Report a vulnerability** button on the Security tab rather than in a public issue. Include steps to reproduce and the macOS and Prefill versions.

Examples of what to report:

- Text from password fields, private browser windows or excluded apps reaching a provider, the activity stream or `~/.prefill`
- API keys written anywhere other than `~/.prefill/config.json`, or that file being readable by other users
- Suggested or inserted text that runs commands or changes data without the user accepting it
