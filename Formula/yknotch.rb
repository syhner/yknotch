class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.3.4.tar.gz"
  sha256 "6e03c89445868414b09f7e1956f8b2ea0cd94eb71a70b12c239d7a3cab820be2"
  license "MIT"
  head "https://github.com/syhner/yknotch.git", branch: "main"

  depends_on macos: :big_sur

  def install
    system "make", "PREFIX=#{prefix}", "VERSION=#{version}"
    system "make", "install", "PREFIX=#{prefix}", "VERSION=#{version}"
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
