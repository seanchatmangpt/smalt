defmodule Smalt.Affidavit.WasmEngineTmpWriteTest do
  use ExUnit.Case, async: true

  alias Smalt.Affidavit.WasmEngine

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "wasm-engine-tmp-test-" <> Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false)
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir}
  end

  test "writes data to a 0600 file with a random name", %{dir: dir} do
    assert {:ok, path} = WasmEngine.write_exclusive_tmp(dir, "payload")
    assert File.read!(path) == "payload"
    assert Path.dirname(path) == dir
    assert String.starts_with?(Path.basename(path), "affidavit-b3sum-")
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
  end

  test "two writes never collide", %{dir: dir} do
    {:ok, a} = WasmEngine.write_exclusive_tmp(dir, "a")
    {:ok, b} = WasmEngine.write_exclusive_tmp(dir, "b")
    refute a == b
    assert File.read!(a) == "a"
    assert File.read!(b) == "b"
  end

  test "returns typed error instead of raising when the directory is missing", %{dir: dir} do
    assert {:error, :enoent} = WasmEngine.write_exclusive_tmp(Path.join(dir, "absent"), "x")
  end

  test "pre-planted symlink at the chosen name is refused and target untouched", %{dir: dir} do
    target = Path.join(dir, "victim")
    File.write!(target, "keep")
    :ok = File.ln_s(target, Path.join(dir, "planted"))

    assert {:error, :eexist} = WasmEngine.write_exclusive_tmp(dir, "evil", name: "planted")
    assert File.read!(target) == "keep"
    assert {:ok, %{type: :symlink}} = File.lstat(Path.join(dir, "planted"))
  end

  test "make_private_dir creates a 0700 directory", %{dir: dir} do
    assert {:ok, path} = WasmEngine.make_private_dir(dir)
    assert Path.dirname(path) == dir
    assert {:ok, %{type: :directory, mode: mode}} = File.lstat(path)
    assert Bitwise.band(mode, 0o777) == 0o700
  end

  test "make_private_dir never collides", %{dir: dir} do
    {:ok, a} = WasmEngine.make_private_dir(dir)
    {:ok, b} = WasmEngine.make_private_dir(dir)
    refute a == b
  end

  test "make_private_dir refuses planted symlink and dir, target untouched", %{dir: dir} do
    target = Path.join(dir, "victim")
    File.mkdir_p!(target)
    File.write!(Path.join(target, "keep"), "keep")
    :ok = File.ln_s(target, Path.join(dir, "planted"))
    File.mkdir_p!(Path.join(dir, "planted-dir"))

    assert {:error, :eexist} = WasmEngine.make_private_dir(dir, name: "planted")
    assert {:error, :eexist} = WasmEngine.make_private_dir(dir, name: "planted-dir")
    assert File.read!(Path.join(target, "keep")) == "keep"
    assert {:ok, %{type: :symlink}} = File.lstat(Path.join(dir, "planted"))
    assert {:ok, %{type: :directory}} = File.lstat(Path.join(dir, "planted-dir"))
  end

  test "make_private_dir with missing parent returns :enoent", %{dir: dir} do
    assert {:error, :enoent} = WasmEngine.make_private_dir(Path.join(dir, "absent"))
  end

  test "make_private_dir with a regular-file parent returns an error and leaves no dir",
       %{dir: dir} do
    file_parent = Path.join(dir, "not-a-dir")
    File.write!(file_parent, "x")

    assert {:error, :enotdir} = WasmEngine.make_private_dir(file_parent, name: "child")
    assert File.regular?(file_parent)
    assert File.ls!(dir) == ["not-a-dir"]
  end

  # The chmod / lstat-mode failure branches (post-mkdir) cannot be forced
  # without a mock or fault injection: File.chmod on a directory we just
  # created and lstat of it do not fail on a healthy local filesystem. Not covered.

  test "close failure is surfaced and the file is removed", %{dir: dir} do
    close = fn io ->
      :ok = File.close(io)
      {:error, :eio}
    end

    assert {:error, :eio} =
             WasmEngine.write_exclusive_tmp(dir, "x", name: "closefail", close: close)

    refute File.exists?(Path.join(dir, "closefail"))
  end

  test "pre-planted dangling symlink is refused and its target is not created", %{dir: dir} do
    target = Path.join(dir, "absent-target")
    :ok = File.ln_s(target, Path.join(dir, "planted"))

    assert {:error, :eexist} = WasmEngine.write_exclusive_tmp(dir, "evil", name: "planted")
    refute File.exists?(target)
  end
end
