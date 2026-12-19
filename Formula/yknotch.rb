class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.3.1.tar.gz"
  sha256 "c1fdd69c69b9159d60b5aa5791418db2a372a1d29d9e2c0b14d5d60c9ca18a95"
  license "MIT"
  head "https://github.com/syhner/yknotch.git", branch: "main"

  depends_on :macos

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
