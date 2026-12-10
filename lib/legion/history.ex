defmodule Legion.History do
  @moduledoc """
  A git history of what Legion is: its modules, hooks, stylesheet and notes,
  committed whenever a turn ends. It lets the model read an earlier version of
  anything it wrote and define it again. The person's data, the conversation
  and the signing secret are left out.
  """

  @tracked "/*\n!/modules/\n!/hooks/\n!/vendor/\n!/shell.css\n!/notes.md\n"
  @as ~w(-c user.name=Legion -c user.email=legion@localhost -c commit.gpgsign=false -c core.hooksPath=/dev/null)
  # Legion may itself have been started from inside a git command.
  @env [{"GIT_DIR", nil}, {"GIT_WORK_TREE", nil}, {"GIT_INDEX_FILE", nil}]

  @doc "Runs git on the history, such as `git([\"log\", \"--oneline\"])`."
  def git(args) do
    with :ok <- ready() do
      case run(args) do
        {output, 0} -> {:ok, output}
        {output, _status} -> {:error, output}
      end
    end
  end

  @doc "Commits whatever has changed. Does nothing if nothing has, or without git."
  def record(message) do
    with :ok <- ready() do
      run(~w(add -A))
      run(@as ++ ["commit", "-q", "-m", message])
      :ok
    end
  end

  # The home may sit inside another repository, so git is always told exactly
  # which one to use.
  defp run(args) do
    home = Legion.home()

    System.cmd("git", ["--git-dir", Path.join(home, ".git"), "--work-tree", home | args],
      cd: home,
      env: @env,
      stderr_to_stdout: true
    )
  end

  defp ready do
    home = Legion.home()

    cond do
      System.find_executable("git") == nil ->
        {:error, "There is no git on this machine, so there is no history."}

      File.exists?(Path.join(home, ".git/info/exclude")) ->
        :ok

      # The exclude file is what keeps data and the secret out, so the
      # history is not ready until it is written.
      true ->
        File.mkdir_p!(home)
        {_, 0} = System.cmd("git", ["init", "-q", home], env: @env, stderr_to_stdout: true)
        File.mkdir_p!(Path.join(home, ".git/info"))
        File.write!(Path.join(home, ".git/info/exclude"), @tracked)
    end
  end
end
