# make DEPS=../your_app/deps
# make test DEPS=../your_app/deps MANTICORE_TEST=127.0.0.1:9308

DEPS ?= deps

all: ebin/manticore.app
	ERL_LIBS=$(DEPS) erlc +debug_info -o ebin src/*.erl

ebin/manticore.app: src/manticore.app.src
	mkdir -p ebin
	cp src/manticore.app.src ebin/manticore.app

# without MANTICORE_TEST only the tests which do not need a server are executed
test: all
	ERL_LIBS=$(DEPS) erlc -pa ebin -o test test/manticore_tests.erl
	ERL_LIBS=$(DEPS) erl -noshell -pa ebin test -eval 'case eunit:test(manticore_tests, [verbose]) of ok -> halt(0); _ -> halt(1) end'

clean:
	rm -rf ebin test/*.beam

.PHONY: all test clean
