PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share/yknotch
VERSION ?= $(shell cat VERSION)

CC ?= clang
OBJCFLAGS = -fobjc-arc
CFLAGS ?= -O2 -Wall -Wextra
FRAMEWORKS = -framework Cocoa -framework QuartzCore -framework AudioToolbox -framework PCSC
SRCS = src/hud.m src/monitor.m src/cli.m src/main.m
HDRS = src/hud.h src/monitor.h src/cli.h

.PHONY: all install uninstall test test-timeout clean

all: yknotch

yknotch: $(SRCS) $(HDRS) VERSION
	$(CC) $(OBJCFLAGS) $(CFLAGS) -DYKNOTCH_VERSION=\"$(VERSION)\" -DYKNOTCH_SOUNDS_DIR=\"$(DATADIR)\" $(FRAMEWORKS) $(SRCS) -o yknotch

install: yknotch
	install -d "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)" \
		"$(DESTDIR)$(PREFIX)/share/zsh/site-functions" \
		"$(DESTDIR)$(PREFIX)/share/bash-completion/completions" \
		"$(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d"
	install -m 755 yknotch "$(DESTDIR)$(BINDIR)/yknotch"
	install -m 644 sounds/prompt.wav "$(DESTDIR)$(DATADIR)/prompt.wav"
	install -m 644 sounds/confirm.wav "$(DESTDIR)$(DATADIR)/confirm.wav"
	install -m 644 sounds/timeout.wav "$(DESTDIR)$(DATADIR)/timeout.wav"
	./yknotch completion zsh > "$(DESTDIR)$(PREFIX)/share/zsh/site-functions/_yknotch"
	./yknotch completion bash > "$(DESTDIR)$(PREFIX)/share/bash-completion/completions/yknotch"
	./yknotch completion fish > "$(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/yknotch.fish"
	chmod 644 \
		"$(DESTDIR)$(PREFIX)/share/zsh/site-functions/_yknotch" \
		"$(DESTDIR)$(PREFIX)/share/bash-completion/completions/yknotch" \
		"$(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/yknotch.fish"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/yknotch"
	rm -f "$(DESTDIR)$(PREFIX)/share/zsh/site-functions/_yknotch"
	rm -f "$(DESTDIR)$(PREFIX)/share/bash-completion/completions/yknotch"
	rm -f "$(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/yknotch.fish"
	rm -rf "$(DESTDIR)$(DATADIR)"

test: yknotch
	./yknotch preview confirm 3

test-timeout: yknotch
	./yknotch preview timeout 3

clean:
	rm -f yknotch
