.PHONY: check test

check:
	bash -n install.sh scripts/amnezia-ru-direct.sh tools/update-ru-cidrs.sh
	shellcheck -S warning install.sh scripts/amnezia-ru-direct.sh tools/update-ru-cidrs.sh

test:
	./install.sh --dry-run
