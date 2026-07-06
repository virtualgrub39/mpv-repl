#!/usr/bin/env janet

(import spork/json :as json)

(var server-host "192.168.50.199")
(var server-port 9000)

(var conn nil)
(def conn-buf @"")

(var next-request-id 0)
(def pending-requests @{}) # requests which have been made, but not yet answered by the server

(defn conn-read-line [] # async, with ev/read
    (while (not (string/find "\n" conn-buf))
        (if-let [chunk (ev/read conn 1024)]
            (buffer/push-string conn-buf chunk)
            (break)
        )
    )
    (if-let [idx (string/find "\n" conn-buf)]
        (let [line (string/slice conn-buf 0 idx)]
            (buffer/blit conn-buf conn-buf 0 (+ idx 1))
            (buffer/popn conn-buf (+ idx 1))
        line)
        nil
    )
)

(defn connect []
    (try
        (do
            (prin "Connecting to " server-host ":" server-port "... ")
            (file/flush stdout)
            (set conn (net/connect server-host server-port))
            (print "OK")
        )([err] (do (print "ERR: " err)) (os/exit 1))
    )    
)

(defn server-send [cmd-list]
    (def id next-request-id)
    (+= next-request-id 1)

    (def server-reply-chan (ev/chan 1))
    (put pending-requests id server-reply-chan)

    (def request @{"command" cmd-list "request_id" id})
    (def bytes (json/encode request))
    (:write conn (string bytes "\n"))

    (def server-reply (ev/take server-reply-chan))
    (def result (get server-reply "error"))

    result
)
(defn server-skip [id] (server-send @["playlist-remove" id]))
(defn server-clear-queue []
    (def res-1 (server-send @["playlist-clear"]))
    (if (not= res-1 "success")
        res-1
        (server-skip "current")))
(defn server-enqueue [path] (server-send @["loadfile" path "append-play"]))
(defn server-play [path] (server-send @["loadfile" path "replace"]))

(defn do-command [command]
    (def parts (string/split " " (string/trim command)))

    (match parts
        ["quit"] (do
            (if conn (:close conn))
            (print "bye~")
            (os/exit 0)   
        )
        ["play-path" path] (server-play path)
        ["words"] (do
            (print "quit")
            (print "words")
            (print "play-path PATH")    
        )
        _ (print "unknown command; type `words` for list of commands")
    )    
)

(defn receive []
    (if-let [line (conn-read-line)]
        (unless (empty? (string/trim line))
            (def reply (json/decode line))
            (def request-id (get reply "request_id"))

            (unless (nil? request-id)
                (if-let [server-reply-chan (get pending-requests request-id)]
                    (do
                        (ev/give server-reply-chan reply)
                        (put pending-requests request-id nil)    
                    )
                    # orphaned responses are not a thing I think - at least they're not a clients (our) problem
                )
            )
        )
        (do
            (print "lost connection to server-host")
            (os/exit 1)
        )
    )
)

(defn start-receiver [] (ev/spawn 
    (try
        (forever (receive))
        ([err]
            (print "receiver error: " err)
            (os/exit 1)    
        )
    )   
))

(defn do-repl [ready-chan input-chan]
    (forever
        (ev/take ready-chan)
        (def input (getline "mpv-repl> "))
        (ev/give input-chan input)
        (if (nil? input) (break))
    )
    nil
)

(defn try-load-config []
    (if-let [contents (slurp "config.json")] (do
        (def config (json/decode contents))
        (set server-host (get config "host"))
        (set server-port (get config "port"))
    ))
)

(defn main [&]
    (try-load-config)
    (connect)
    (start-receiver)
    (print "MPV API client")
    (print "type `words` for list of commands")

    (def ready-chan (ev/thread-chan 1))
    (def input-chan (ev/thread-chan 1))

    (ev/spawn-thread (do-repl ready-chan input-chan))

    (ev/give ready-chan true)

    (forever
        (def input (ev/take input-chan))
        (if (nil? input)
            (do
                (if conn (:close conn))
                (print "bye~")
                (os/exit 0))
            (do
                (if-let [res (do-command input)]
                  (print ":: " res))
                (ev/give ready-chan true))
        )    
    )
)
