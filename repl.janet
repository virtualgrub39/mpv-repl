#!/usr/bin/env janet

(import spork/json :as json)
(import spork/http :as http)

(var display-host "futro-s740.lan")
(var display-port 9000)
(var api-root "http://192.168.50.249/media-json/lowres/")
(var file-root "http://192.168.50.249/media/lowres/")
(defn try-load-config []
    (if-let [contents (slurp "config.json")] (do
        (def config (json/decode contents))
        (set display-host (get config "display-host"))
        (set display-port (get config "display-port"))
        (set api-root (get config "api-root"))
        (set file-root (get config "file-root"))
    ))
)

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
    (def resp (http/request "GET" (string api-root name "/")))
    
    (unless (= (resp :status) 200)
        (print "ERR (" name "): " (resp :status))
        (os/exit 1)
    )

    (def raw-list (json/decode (resp :body) true))
    (keep |(if (= ($ :type) "file") ($ :name)) raw-list)
)

(defn fetch-available-list []
    (prin "Fetching listing from " api-root "... ")
    (file/flush stdout)

    (def resp (http/request "GET" api-root))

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

(defn display-query [cmd-list]
    (def id next-request-id)
    (+= next-request-id 1)

    (def display-reply-chan (ev/chan 1))
    (put pending-requests id display-reply-chan)

    (def request @{"command" cmd-list "request_id" id})
    (def bytes (json/encode request))
    (:write conn (string bytes "\n"))

    (ev/take display-reply-chan)
)

(defn display-send-batch [cmd-lists] # should be faster for batch-requests? I did not see any improvements though...
    (def chans @[])
    (def buf @"")

    (each cmd cmd-lists
        (def id next-request-id)
        (+= next-request-id 1)

        (def display-reply-chan (ev/chan 1))
        (put pending-requests id display-reply-chan)
        (array/push chans display-reply-chan)

        (def request @{"command" cmd "request_id" id})
        (buffer/push-string buf (json/encode request))
        (buffer/push-string buf "\n"))

    (:write conn buf)

    (var final-result "success")
    (each ch chans
        (def display-reply (ev/take ch))
        (def result (get display-reply "error"))
        (if (not= result "success")
        (set final-result result)))

    final-result
)

(defn display-remove [id] (display-send @["playlist-remove" id]))
(defn display-skip [n] (display-send @["add" "playlist-pos" n]))
(defn display-clear-queue []
    (def res-1 (display-send @["playlist-clear"]))
    (if (not= res-1 "success")
        res-1
        (display-remove "current")
    )
)
(defn display-enqueue [path] (display-send @["loadfile" path "append-play"]))
(defn display-play [path] (display-send @["loadfile" path "replace"]))
(defn display-pause [val] (display-send @["set_property" "pause" val]))
(defn display-volume [val] (display-send @["set_property" "volume" val]))
(defn display-subs [sid] (if (nil? sid)
    (display-send @["cycle" "sid"])
    (display-send @["set_property" "sid" sid])
))
(defn display-audio [aid] (if (nil? aid)
    (display-send @["cycle" "aid"])
    (display-send @["set_property" "aid" aid])
))

(defn display-enqueue-name [name]
    (try 
        (do
        (def files (get available-list name))
        (if (nil? files) (error "invalid name"))
        
        (def cmd-list @[])
        (each file files
            (array/push cmd-list @["loadfile" (string file-root name "/" file) "append-play"]))
        
        (display-send-batch cmd-list))
        ([_] (print "invalid name; type `list` for list of names"))
    )
)

(defn display-query-tracks [track-type labl]
    (def reply (display-query @["get_property" "track-list"]))
    (if (= (get reply "error") "success")
        (let [tracks (get reply "data")]
            (each track tracks
                (if (= (get track "type") track-type)
                    (let [id (get track "id")
                          lang (get track "lang" "unknown")
                          title (get track "title" "No Title")
                          active (if (get track "selected") " *ACTIVE*" "")]
                        (print (string "  " labl ": " id " [" lang "] - " title active))
                    )
                )
            )
        )
        (print "ERR fetching tracks: " (get reply "error")))
    nil
)

(defn display-query-status []
    (def title-rep (display-query @["get_property" "media-title"]))
    (def time-rep (display-query @["get_property" "time-pos"]))
    (def dur-rep (display-query @["get_property" "duration"]))
    
    (if (= (get title-rep "error") "success")
        (let [title (get title-rep "data" "Unknown")
              curr (math/floor (get time-rep "data" 0))
              total (math/floor (get dur-rep "data" 0))]
            (print (string "Playing: " title " [" (string curr) "s / " (string total) "s]")))
        (print "Nothing currently playing."))
    nil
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
        ["play-path" path] (display-play path)
        ["enqueue" name] (display-enqueue-name name)
        ["clear"] (display-clear-queue)
        ["pause"] (display-pause true)
        ["unpause"] (display-pause false)
        ["volume" val] (display-volume val)
        ["skip" n] (display-skip n)
        ["skip"] (display-skip 1)
        ["subs"] (display-subs nil)
        ["subs" sid] (display-subs sid)
        ["audio"] (display-audio nil)
        ["audio" aid] (display-audio aid)
        ["query" "subs"] (display-query-tracks "sub" "SID")
        ["query" "audio"] (display-query-tracks "audio" "AID")
        ["status"] (display-query-status)
        ["words"] (do
            (print "quit")
            (print "words")
            (print "clear")
            (print "play-path PATH") 
            (print "play NAME")
            (print "enqueue NAME")
            (print "reload list")
            (print "list [NAME=all]")
            (print "query subs/audio")
            (print "audio [AID=cycle]")
            (print "subs [SID=cycle]")
            (print "skip [COUNT=1]")
            (print "volume VAL")
            (print "pause")
            (print "unpause")
            (print "status")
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
