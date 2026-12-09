.PHONY: check test windows-check

check:
	bash -n install.sh scripts/amnezia-ru-direct.sh tools/update-ru-cidrs.sh
	shellcheck -S warning install.sh scripts/amnezia-ru-direct.sh tools/update-ru-cidrs.sh

test:
	./install.sh --dry-run

windows-check:
	pwsh -NoProfile -File windows/tests/Run-Tests.ps1
	pwsh -NoProfile -File windows/install.ps1 -DryRun
