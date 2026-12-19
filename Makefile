PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share/yknotch
VERSION ?= 0.3.0

CC ?= clang
CFLAGS ?= -fobjc-arc -O2 -Wall -Wextra
FRAMEWORKS = -framework Cocoa -framework QuartzCore -framework AudioToolbox -framework CryptoTokenKit

.PHONY: all install uninstall test test-timeout clean

all: yknotch

yknotch: src/yknotch.m
	$(CC) $(CFLAGS) -DYKNOTCH_VERSION=\"$(VERSION)\" -DYKNOTCH_SOUNDS_DIR=\"$(DATADIR)\" $(FRAMEWORKS) src/yknotch.m -o yknotch

install: yknotch
	install -d $(DESTDIR)$(BINDIR) $(DESTDIR)$(DATADIR) \
		$(DESTDIR)$(PREFIX)/share/zsh/site-functions \
		$(DESTDIR)$(PREFIX)/share/bash-completion/completions \
		$(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d
	install -m 755 yknotch $(DESTDIR)$(BINDIR)/yknotch
	install -m 644 sounds/prompt.wav $(DESTDIR)$(DATADIR)/prompt.wav
	install -m 644 sounds/confirm.wav $(DESTDIR)$(DATADIR)/confirm.wav
	install -m 644 sounds/timeout.wav $(DESTDIR)$(DATADIR)/timeout.wav
	./yknotch completion zsh > $(DESTDIR)$(PREFIX)/share/zsh/site-functions/_yknotch
	./yknotch completion bash > $(DESTDIR)$(PREFIX)/share/bash-completion/completions/yknotch
	./yknotch completion fish > $(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/yknotch.fish

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/yknotch
	rm -f $(DESTDIR)$(PREFIX)/share/zsh/site-functions/_yknotch
	rm -f $(DESTDIR)$(PREFIX)/share/bash-completion/completions/yknotch
	rm -f $(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/yknotch.fish
	rm -rf $(DESTDIR)$(DATADIR)

test: yknotch
	./yknotch preview confirm 3

test-timeout: yknotch
	./yknotch preview timeout 3

clean:
	rm -f yknotch
