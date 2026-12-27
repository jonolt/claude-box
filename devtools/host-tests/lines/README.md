# Parse fixtures – never run these

The three `*.parse-only` files are start's printed recovery lines (claude-box-start on box/base-only 0797b11;
unchanged at fb36913, which changed only tests/) with one host's paths filled in. They exist only for T8
(../t/T8.sh, described in ../HOST-TESTS.md), which PARSES them (`bash -n`, `zsh -n`, `fish -n`). Running one would act on /etc/claude-box
or delete files in /root as root. The `.parse-only` name (not `.sh`) is the in-file-name marker; the content is
kept byte-identical to start's text, so no marker line is added inside.

| file | what it is | sha256 |
|---|---|---|
| `reinstall.parse-only` | the reinstall copy pipe (plugin -> /etc/claude-box/plugins) | 72d9795a670792d6dc43cffcd592b8b30ac2e6b078a7c181b3ca3993bca9cba3 |
| `move-aside.parse-only` | the move-aside line (plugin -> a new /root folder) | a0771920a04f17dbe8fcd318f58b021f0b15803fe59a3c90cd170d29a77a8bbd |
| `cleanup.parse-only` | the list/remove line for a left-over /root/claude-box-reinstall.* copy | 2a55627ace43ff1a06ea61b78835cf13ae027fdf4a72668331936acc0a3ab948 |

Regenerate them (and the hashes here and in T8) when start's printed lines change.
