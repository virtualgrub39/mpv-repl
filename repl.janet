#!/usr/bin/env janet

(import spork/json :as json)
(import spork/http :as http)

(var display-host "192.168.50.199")
(var display-port 9000)
(var file-root "http://192.168.50.249/media-json/lowres/")

(var conn nil)
(def conn-buf @"")

(var next-request-id 0)
(def pending-requests @{}) # requests which have been made, but have not yet been answered by the server

(def available-list @{}) # series name to episode list map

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

(defn display-connect []
    (try (do
            (if conn (:close conn))
            (prin "Connecting to " display-host ":" display-port "... ")
            (file/flush stdout)
            (set conn (net/connect display-host display-port))
            (print "OK")
    )
    ([err] (do (print "ERR: " err)) (os/exit 1))
    )    
)

(defn fetch-files-for-name [name]
    (def resp (http/request "GET" (string file-root name "/")))
    
    (unless (= (resp :status) 200)
        (print "ERR (" name "): " (resp :status))
        (os/exit 1)
    )

    (def raw-list (json/decode (resp :body) true))
    (keep |(if (= ($ :type) "file") ($ :name)) raw-list)
)

(defn fetch-available-list []
    (prin "Fetching listing from " file-root "... ")
    (file/flush stdout)

    (def resp (http/request "GET" file-root))

    (unless (= (resp :status) 200)
        (print "ERR: " (resp :status))   
        (os/exit 1)
    )

    (def raw-list (json/decode (resp :body) true))
    (def name-list 
        (keep |(if (= ($ :type) "directory") ($ :name))
        raw-list
    ))
    (each name name-list
        (def files (fetch-files-for-name name))  
        (put available-list name (sort files))  
    )
    (print "OK")
)

(defn display-send [cmd-list]
    (def id next-request-id)
    (+= next-request-id 1)

    (def display-reply-chan (ev/chan 1))
    (put pending-requests id display-reply-chan)

    (def request @{"command" cmd-list "request_id" id})
    (def bytes (json/encode request))
    (:write conn (string bytes "\n"))

    (def display-reply (ev/take display-reply-chan))
    (def result (get display-reply "error"))

    result
)
(defn display-skip [id] (display-send @["playlist-remove" id]))
(defn display-clear-queue []
    (def res-1 (display-send @["playlist-clear"]))
    (if (not= res-1 "success")
        res-1
        (display-skip "current")))
(defn display-enqueue [path] (display-send @["loadfile" path "append-play"]))
(defn display-play [path] (display-send @["loadfile" path "replace"]))

(defn display-enqueue-name [name]
    (try (do
        (var result nil)
        (each file (get available-list name)
            (set result (display-enqueue (string file-root name "/" file)))
            (if (not= result "success") (break))
        )
        result
        ) ([_] (print "invalid name; type `list` for list of names"))
    )
)

(defn do-command [command]
    (def parts (string/split " " (string/trim command)))

    (match parts
        ["quit"] (do
            (if conn (:close conn))
            (print "bye~")
            (os/exit 0)   
        )
        ["reload" "list"] (fetch-available-list)
        ["list" name] (try
            (each file (get available-list name) (print file))
            ([_] (print "invalid name; type `list` for list of names"))
        )
        ["list"] (each item (keys available-list) (print item))
        ["play" name] (do
            (display-clear-queue)
            (display-enqueue-name name)
        )
        ["enqueue" name] (display-enqueue-name name)
        ["clear"] (display-clear-queue)
        ["play-path" path] (display-play path)
        ["words"] (do
            (print "quit")
            (print "words")
            (print "clear")
            (print "play-path PATH") 
            (print "play NAME")
            (print "enqueue NAME")
            (print "reload list")
            (print "list")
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
                (if-let [display-reply-chan (get pending-requests request-id)]
                    (do
                        (ev/give display-reply-chan reply)
                        (put pending-requests request-id nil)    
                    )
                    # orphaned responses are not a thing I think - at least they're not the clients (our) problem
                )
            )
        )
        (do
            (print "lost connection to display-host")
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
        (set display-host (get config "display-host"))
        (set display-port (get config "display-port"))
        (set file-root (get config "file-root"))
    ))
)

(defn main [&]
    (try-load-config)
    (display-connect)
    (fetch-available-list)
    (start-receiver)
    (print "\nMPV API client")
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
                    (print ":: " res)
                )
                (ev/give ready-chan true))
        )    
    )
)
