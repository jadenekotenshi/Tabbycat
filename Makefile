# Tests on the development machine.  The program itself is built on NeXTSTEP 3.3 (Makefile.nextstep)
# or OPENSTEP 4.2 (Makefile.openstep).
CC     = cc
CFLAGS = -std=c89 -pedantic -Wall -Wextra -Wno-unused-parameter -Wdeclaration-after-statement -g

test: build/test_shelf build/test_track build/test_launch
	build/test_shelf
	build/test_track
	build/test_launch

san:
	mkdir -p build
	$(CC) $(CFLAGS) -fsanitize=address,undefined tests/test_shelf.c core/shelf.c -o build/test_san
	build/test_san
	$(CC) $(CFLAGS) -fsanitize=address,undefined tests/test_track.c core/track.c core/shelf.c -o build/track_san
	build/track_san
	$(CC) -Wall -Wextra -g -fsanitize=address,undefined tests/test_launch.c core/launch.c -o build/launch_san
	build/launch_san

build/test_shelf: tests/test_shelf.c core/shelf.c core/shelf.h
	mkdir -p build
	$(CC) $(CFLAGS) tests/test_shelf.c core/shelf.c -o $@

build/test_track: tests/test_track.c core/track.c core/track.h core/shelf.c core/shelf.h
	mkdir -p build
	$(CC) $(CFLAGS) tests/test_track.c core/track.c core/shelf.c -o $@

# wait3 is not in strict C89 or POSIX
build/test_launch: tests/test_launch.c core/launch.c core/launch.h
	mkdir -p build
	$(CC) -Wall -Wextra -Wdeclaration-after-statement -g tests/test_launch.c core/launch.c -o $@

clean:
	rm -rf build

.PHONY: test san clean
