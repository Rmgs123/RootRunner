extends RefCounted
## Искусственные показания для автономного просмотра. Сети, SSH и команд здесь нет.
## Ключи совпадают с идентификаторами стоек в server_room.gd.

const STATES := {
	"rack-left": "running",
	"rack-right": "stopped",
	"A03": "unknown",
	"B07": "stopped",
	"A08": "unknown",
}


static func state_of(id: String) -> String:
	return STATES.get(id, "running")
