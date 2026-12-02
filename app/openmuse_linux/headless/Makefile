REPO := $(abspath ../../..)
CARGO ?= cargo +1.90.0
PYTHON ?= python3

.PHONY: verify images benchmark
verify:
	cd $(REPO) && $(CARGO) fmt -p openmuse-shared-runtime -- --check
	cd $(REPO) && $(CARGO) clippy -p openmuse-shared-runtime --all-targets -- -D warnings
	cd $(REPO) && $(CARGO) build --locked --release -p openmuse-shared-runtime
	cd $(REPO) && $(CARGO) test -p openmuse-office-docx -p openmuse-plugin-protocol -p openmuse-shared-runtime
	node --test test/*.test.mjs
	$(PYTHON) test_shared.py
	$(PYTHON) test_agent.py
	$(PYTHON) test_dsh.py --rounds 30

images:
	cd $(REPO) && docker build -f crates/openmuse-shared-runtime/Dockerfile -t openmuse-shared:1.0.4-local .
	cd $(REPO) && docker build -f app/openmuse_linux/headless/Dockerfile -t openmuse-agent:1.0.4-local .

# GVISOR_DIR and EXECD must point to verified binaries for the host Linux arch.
# Reproduction currently targets Linux ARM64 inside Docker Desktop.
benchmark:
	test -n "$(GVISOR_DIR)" && test -n "$(EXECD)"
	$(PYTHON) measure_linux.py --image openmuse-agent:1.0.4-local --shared-image openmuse-shared:1.0.4-local --gvisor "$(GVISOR_DIR)" --execd "$(EXECD)" --counts 0,1,2 --iterations 3 --tasks 5 --output "$(REPO)/docs/evidence/headless-runtime-1.0.4/reproduction"
	$(PYTHON) -c 'import json; d=json.load(open("$(REPO)/docs/evidence/headless-runtime-1.0.4/reproduction/linux-results.json")); assert len(d["results"]) == 18 and all(r.get("status") != "failed" and r["oomKills"] == 0 for r in d["results"])'
