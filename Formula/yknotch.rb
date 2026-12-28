class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.5.0.tar.gz"
  sha256 "97dd23d36d17b0ec6473acef176896dd3b08c02bde1a485ce2e1cf0b74f2d0e8"
  license "MIT"
  head "https://github.com/syhner/yknotch.git", branch: "main"

  depends_on macos: :big_sur

  def install
    system "make", "PREFIX=#{prefix}", "VERSION=#{version}"
    system "make", "install", "PREFIX=#{prefix}", "VERSION=#{version}"
  end

  def caveats
    <<~EOS
      To start yknotch at login:
        brew services start yknotch

      Preview the notch HUD animation:
        yknotch preview
    EOS
  end

  service do
    run [opt_bin/"yknotch", "run"]
    keep_alive true
    process_type :interactive
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/yknotch --version")
  end
end
