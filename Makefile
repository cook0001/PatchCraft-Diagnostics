.PHONY: app test clean

app:
	./scripts/build-app.sh

test:
	zsh -n collector/Collect-PatchCraft-Diagnostics.command
	mkdir -p build
	clang -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -mmacosx-version-min=10.13 \
		-isysroot "$$(xcrun --show-sdk-path)" -framework Foundation -framework Security \
		src/PCDDiagnosticsRunner.m src/PCDEnvelopeEncryptor.m src/PCDUploadClient.m tests/test_runner.m -o build/test_runner
	./build/test_runner
	python3 -m unittest discover -s tests -v

clean:
	rm -rf build dist
