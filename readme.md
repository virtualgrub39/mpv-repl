# MPV-REPL

Simple terminal REPL for controling MPV IPC interface, forwarded to TCP.

At the same time: my first LISP and janet program: I think I like it!

I don't think anyone but me will find this useful, but just in case, or for my future self:

## DEPENDENCIES

You need `janet` itself, as well as its package manager `jpm`. From `jpm` you need the `spork` package for json parsing and http requests:

```bash
sudo jpm install spork
```

Project itself depends on at two services:
- MPV IPC unix socket forwarded to TCP (ex. using socat) - the "display" server
- An http server, doing double-duty:
1. hosting json autoindexing
2. hosting video files over http

The hosted directory is expected to have a pretty flat format of `name/name_XX.whatever`. Files can be hosted on the same server, as the display (mpv) server, but in my case it's separate device.

## USAGE

You must modify [config.json](config.json) to fit your environment.

Then, you can run:

```bash
./repl.janet
```

And use `words` command to list all available commands.

## LICENSE

This project is [UNLICENSE](UNLICENSE)D
