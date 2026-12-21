class Yknotch < Formula
  desc "Native macOS notch HUD for YubiKey touch prompts"
  homepage "https://github.com/syhner/yknotch"
  url "https://github.com/syhner/yknotch/archive/refs/tags/v0.4.0.tar.gz"
  sha256 "137bd4e7f5191fc34f66faa5e303c7ca6cf27847377f2461d5feff8340f4742b"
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
