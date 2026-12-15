; A file with a namespace, for the test of `load-file` in src/main.zig. Its
; private `helper` has the name of a public function of my.util.
(ns app
  (:require [my.util]))
(defn- helper [] :app)
(defn run [] [(helper) (my.util/helper)])
