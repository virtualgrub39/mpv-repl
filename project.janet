(declare-project
    :name "mpv-repl"
    :description "An async REPL client for MPV"
    :dependencies ["https://github.com/janet-lang/spork.git"]
)

(declare-executable
    :name "mpv-repl"
    :entry "repl.janet"
)
