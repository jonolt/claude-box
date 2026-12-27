# Parse fixtures – never run these

start's printed recovery lines (box/base-only 0797b11) with this host's paths filled in, for T8 of ../HOST-TESTS.md:
`reinstall.sh` (the reinstall copy pipe), `move-aside.sh`, `cleanup.sh`. Only ever parse them (`bash -n`, `zsh -n`,
`fish -n`); running them would act on /etc/claude-box. Regenerate them when start's printed lines change.
