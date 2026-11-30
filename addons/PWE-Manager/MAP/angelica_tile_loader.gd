extends Node

# ====================================================
# Lade-Threads der Kacheln (Performance-Fahrplan P5-D), ein Knoten an der Wurzel des Spiels für die ganze Sitzung
# (angelica_tiles.gd holt ihn mit of()). THREADS eigene Threads laden Szenen (ResourceLoader.load) aus einer Warteschlange.
# Warum nicht je Welt ein Thread: glibc gibt jedem neuen Thread einen eigenen Speicherbereich, der nach dem Freigeben belegt
# bleibt (Vulkan, drei Maps im Kreis: +2 GB je Runde). Warum nicht der WorkerThreadPool: dort geladene Kacheln hielten über
# den Weltwechsel ~2.900 Ressourcen fest (Wiederbesuch s9: 7.245 statt 4.389).
# Ein Auftrag (Job) gehört dem Anfragenden; wird er verworfen (cancel), lädt der Thread ihn nicht mehr bzw. vergisst das
# Ergebnis. Beim Beenden des Spiels warten die Threads ihren laufenden Auftrag ab.
# ====================================================

const NODE_NAME = "Kachel_Lader"
const THREADS = 2

var _threads: Array = []
var _queue: Array = [] # Jobs, nach order (Priorität: kleiner zuerst)
var _lock = Mutex.new()
var _sem = Semaphore.new()
var _quit = false


# Der Lader der Sitzung (beim ersten Aufruf an der Wurzel angelegt)
static func of(tree: SceneTree):
	var n = tree.root.get_node_or_null(NODE_NAME)
	if n == null:
		n = load("res://addons/PWE-Manager/MAP/angelica_tile_loader.gd").new()
		n.name = NODE_NAME
		tree.root.add_child(n)
	return n

func _enter_tree() -> void:
	if _threads.is_empty():
		for i in THREADS:
			var t = Thread.new()
			t.start(_run)
			_threads.append(t)

func _exit_tree() -> void:
	_lock.lock()
	_quit = true
	_queue.clear()
	_lock.unlock()
	for t in _threads:
		_sem.post()
	for t in _threads:
		t.wait_to_finish()
	_threads.clear()

# Szene laden lassen -> Job (is_done, scene, ms; cancel)
func request(path: String, order: float) -> Job:
	var job = Job.new()
	job.path = path
	job.order = order
	_lock.lock()
	_queue.append(job)
	_queue.sort_custom(func(a, b): return a.order < b.order)
	_lock.unlock()
	_sem.post()
	return job

func _run() -> void:
	while true:
		_sem.wait()
		_lock.lock()
		if _quit:
			_lock.unlock()
			return
		var job: Job = _queue.pop_front() if not _queue.is_empty() else null
		_lock.unlock()
		if job == null or job.is_cancelled():
			continue
		var t0 = Time.get_ticks_msec()
		var s = ResourceLoader.load(job.path, "PackedScene", ResourceLoader.CACHE_MODE_REUSE) as PackedScene
		job.finish(s, Time.get_ticks_msec() - t0)


class Job extends RefCounted:
	var path = ""
	var order = 0.0
	var scene: PackedScene = null
	var ms = 0
	var _done = false
	var _cancelled = false
	var _m = Mutex.new()

	func finish(s: PackedScene, p_ms: int) -> void:
		_m.lock()
		if not _cancelled:
			scene = s
		ms = p_ms
		_done = true
		_m.unlock()

	func is_done() -> bool:
		_m.lock()
		var d = _done
		_m.unlock()
		return d

	func cancel() -> void:
		_m.lock()
		_cancelled = true
		scene = null
		_m.unlock()

	func is_cancelled() -> bool:
		_m.lock()
		var c = _cancelled
		_m.unlock()
		return c
