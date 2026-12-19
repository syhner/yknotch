class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.2.0.tar.gz"
  sha256 "24fc461630a6187840769bbd3261a5c0c476ca28ae237623f8b86cd5a6a6d485"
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
