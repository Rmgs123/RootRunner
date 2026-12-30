//! Windows получает только один бит «показать окно». У события нет тела сообщения,
//! подтверждения, номера процесса или возможности запустить произвольное действие.
use std::{
    hash::{DefaultHasher, Hash, Hasher},
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    path::Path,
    ptr::{null, null_mut},
};

use windows_sys::Win32::{
    Foundation::{
        ERROR_ALREADY_EXISTS, ERROR_NO_MORE_ITEMS, GetLastError, HANDLE, HWND, WAIT_OBJECT_0,
    },
    System::Memory::{
        GetProcessHeap, HeapLock, HeapUnlock, HeapWalk, MEM_COMMIT, MEM_PRIVATE,
        MEMORY_BASIC_INFORMATION, PAGE_GUARD, PROCESS_HEAP_ENTRY, VirtualQuery, VirtualUnlock,
    },
    System::Threading::{CreateEventW, GetCurrentProcessId, SetEvent, WaitForSingleObject},
    UI::WindowsAndMessaging::{
        GetWindowThreadProcessId, IsWindowVisible, SW_HIDE, SW_SHOW, SW_SHOWMAXIMIZED, ShowWindow,
    },
};

pub struct Instance(OwnedHandle);

impl Instance {
    pub fn first(dir: &Path, demo: bool) -> std::io::Result<Option<Self>> {
        std::fs::create_dir_all(dir)?;
        let mut key = DefaultHasher::new();
        dir.canonicalize()?
            .as_os_str()
            .to_ascii_lowercase()
            .hash(&mut key);
        let name: Vec<_> = format!(r"Local\RootRunner-{}-{:016x}", u8::from(demo), key.finish())
            .encode_utf16()
            .chain([0])
            .collect();
        // SAFETY: нуль в конце UTF-16, стандартная защита Windows, без наследования.
        // Создание атомарно. Автосброс сохраняет сигнал до первого опроса даже при долгом старте.
        let raw = unsafe { CreateEventW(null(), 0, 0, name.as_ptr()) };
        if raw.is_null() {
            return Err(std::io::Error::last_os_error());
        }
        // SAFETY: читаем результат CreateEventW на том же потоке до следующего вызова Windows.
        let existed = unsafe { GetLastError() } == ERROR_ALREADY_EXISTS;
        // SAFETY: свежий валидный HANDLE передаётся ровно одному владельцу.
        let event = Self(unsafe { OwnedHandle::from_raw_handle(raw) });
        if !existed {
            return Ok(Some(event));
        }
        // SAFETY: дескриптор события жив до конца вызова. Не ждём зависшего окна.
        if unsafe { SetEvent(event.0.as_raw_handle()) } == 0 {
            return Err(std::io::Error::last_os_error());
        }
        Ok(None)
    }

    pub fn wake(&self) -> bool {
        // SAFETY: заимствование удерживает событие открытым, ожидание нулевое.
        unsafe { WaitForSingleObject(self.0.as_raw_handle(), 0) == WAIT_OBJECT_0 }
    }
}

/// Системная куча выдаёт куски крупнее прямо у Windows. Паролей и ключей такого размера нет.
const LARGE: u32 = 0x7F000;

/// Участок адресов. Участки одного выделения Windows идут подряд с общим `owner`.
struct Span {
    base: usize,
    size: usize,
    owner: usize,
    private: bool,
    keep: bool,
}

fn spans() -> Vec<Span> {
    let mut list = Vec::with_capacity(1 << 14);
    let mut at = 0usize;
    // SAFETY: нулевая структура допустима, VirtualQuery заполняет её и только читает карту адресов.
    let mut info: MEMORY_BASIC_INFORMATION = unsafe { std::mem::zeroed() };
    let size = size_of::<MEMORY_BASIC_INFORMATION>();
    while unsafe { VirtualQuery(at as _, &mut info, size) } != 0 {
        let base = info.BaseAddress as usize;
        if info.State == MEM_COMMIT {
            list.push(Span {
                base,
                size: info.RegionSize,
                owner: info.AllocationBase as usize,
                private: info.Type == MEM_PRIVATE,
                // Сторожевая страница бывает у стека потока.
                keep: info.Protect & PAGE_GUARD != 0,
            });
        }
        let Some(next) = base.checked_add(info.RegionSize) else {
            break;
        };
        at = next;
    }
    list
}

/// Отмечает участки кучи с мелкими кусками. Внутри нет выделений памяти: куча заперта этим потоком.
fn keep_heap(list: &mut [Span], heap: HANDLE) -> bool {
    // SAFETY: куча процесса живёт до его конца. Пока она заперта, записи обхода верны.
    unsafe {
        if HeapLock(heap) == 0 {
            return false;
        }
        let mut entry: PROCESS_HEAP_ENTRY = std::mem::zeroed();
        entry.lpData = null_mut();
        while HeapWalk(heap, &mut entry) != 0 {
            if entry.cbData < LARGE {
                let at = entry.lpData as usize;
                let i = list.partition_point(|span| span.base <= at);
                if i > 0 && at - list[i - 1].base < list[i - 1].size {
                    list[i - 1].keep = true;
                }
            }
        }
        let whole = GetLastError() == ERROR_NO_MORE_ITEMS;
        HeapUnlock(heap);
        whole
    }
}

/// Отдаёт Windows память, которая в трее не нужна: код и буферы движка и драйвера видеокарты.
/// Содержимое не теряется и возвращается при первом обращении. Куча с паролями и ключами и стеки
/// остаются в памяти, чтобы программа сама не отправляла их в файл подкачки.
/// Возвращает, сколько байт просмотрено для отдачи.
pub fn rest() -> usize {
    let mut list = spans();
    // SAFETY: функция без условий, даёт кучу текущего процесса.
    let known = keep_heap(&mut list, unsafe { GetProcessHeap() });
    let mut given = 0;
    for group in list.chunk_by(|a, b| a.owner == b.owner) {
        let private = group.iter().any(|span| span.private);
        if private && (!known || group.iter().any(|span| span.keep)) {
            continue;
        }
        for span in group {
            // SAFETY: для незапертых страниц вызов только убирает их из рабочего набора и отвечает
            // ошибкой, данные целы. Участок мог уже исчезнуть, Windows это проверяет.
            unsafe { VirtualUnlock(span.base as _, span.size) };
            given += span.size;
        }
    }
    given
}

pub fn visible(handle: i64, show: bool, maximized: bool) -> bool {
    let hwnd = handle as HWND;
    let mut pid = 0;
    // SAFETY: Windows проверяет HWND, pid указывает на локальное число. Только своё окно.
    if hwnd.is_null()
        || unsafe { GetWindowThreadProcessId(hwnd, &mut pid) == 0 || pid != GetCurrentProcessId() }
    {
        return false;
    }
    let mode = if !show {
        SW_HIDE
    } else if maximized {
        SW_SHOWMAXIMIZED
    } else {
        SW_SHOW
    };
    // SAFETY: окно движка на потоке интерфейса. ShowWindow сообщает прошлую видимость.
    unsafe {
        ShowWindow(hwnd, mode);
        (IsWindowVisible(hwnd) != 0) == show
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::System::{
        ProcessStatus::{K32QueryWorkingSetEx, PSAPI_WORKING_SET_EX_INFORMATION},
        Threading::GetCurrentProcess,
    };

    fn resident(at: *const u8) -> bool {
        // SAFETY: запрос о своём адресе, буфер и его размер совпадают.
        unsafe {
            let mut info: PSAPI_WORKING_SET_EX_INFORMATION = std::mem::zeroed();
            info.VirtualAddress = at as _;
            let size = size_of::<PSAPI_WORKING_SET_EX_INFORMATION>() as u32;
            assert_ne!(
                K32QueryWorkingSetEx(GetCurrentProcess(), &mut info as *mut _ as _, size),
                0
            );
            info.VirtualAttributes.Flags & 1 == 1
        }
    }

    #[test]
    fn rest_gives_big_buffers_back_and_keeps_secrets_resident() {
        let big = vec![7u8; 64 << 20];
        let secrets: Vec<String> = (0..2000).map(|i| format!("пароль {i}")).collect();
        let on_stack = [3u8; 64];
        let middle = &big[32 << 20];
        assert!(resident(middle));
        assert!(rest() > big.len());
        assert!(!resident(middle), "буфер остался в памяти");
        assert!(secrets.iter().all(|s| resident(s.as_ptr())), "пароль ушёл");
        assert!(resident(std::hint::black_box(&on_stack).as_ptr()));
        assert!(big.iter().all(|&b| b == 7), "данные потерялись");
    }
}
