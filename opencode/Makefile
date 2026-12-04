.PHONY: test
test:
	node --test --test-reporter=spec test/*.test.mjs

.PHONY: test-native
test-native:
	node test/native/run.mjs
	node test/native/run.mjs transcript
