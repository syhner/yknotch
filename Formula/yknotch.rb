class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "7f71202a1ea2be69e76ef54871687f0ac6839b95e5e95eed75d88ec5a5c813e8"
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
