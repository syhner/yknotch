PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share/yknotch
VERSION ?= 0.1.0

CC ?= clang
CFLAGS ?= -fobjc-arc -O2 -Wall -Wextra
FRAMEWORKS = -framework Cocoa -framework QuartzCore -framework AudioToolbox

.PHONY: all install uninstall test test-timeout clean

all: yknotch

yknotch: src/yknotch.m
	$(CC) $(CFLAGS) -DYKNOTCH_VERSION=\"$(VERSION)\" -DYKNOTCH_SOUNDS_DIR=\"$(DATADIR)\" $(FRAMEWORKS) src/yknotch.m -o yknotch

install: yknotch
	install -d $(DESTDIR)$(BINDIR) $(DESTDIR)$(DATADIR)
	install -m 755 yknotch $(DESTDIR)$(BINDIR)/yknotch
	install -m 644 sounds/prompt.wav $(DESTDIR)$(DATADIR)/prompt.wav
	install -m 644 sounds/confirm.wav $(DESTDIR)$(DATADIR)/confirm.wav
	install -m 644 sounds/timeout.wav $(DESTDIR)$(DATADIR)/timeout.wav

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/yknotch
	rm -rf $(DESTDIR)$(DATADIR)

test: yknotch
	./yknotch --test 3

test-timeout: yknotch
	./yknotch --test-timeout 3

clean:
	rm -f yknotch
