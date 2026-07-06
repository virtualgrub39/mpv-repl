# MPV-REPL

Simple terminal REPL for controling MPV IPC interface, forwarded to TCP.

At the same time: my first LISP and janet program: I think I like it!

I don't think anyone but me will find this useful, but just in case, or for my future self:

## DEPENDENCIES

You need `janet` itself, as well as its package manager `jpm`. From `jpm` you need the `spork` package for json parsing:

```bash
sudo jpm install spork
```

## USAGE

You must modify [config.json](config.json) to fit your environment.

Then, you can run:

```bash
./repl.janet
```

And use `words` command to list all available commands.

## LICENSE

This project is [UNLICENSE](UNLICENSE)D
