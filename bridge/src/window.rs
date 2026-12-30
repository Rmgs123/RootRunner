//! Windows получает только один бит «показать окно». У события нет тела сообщения,
//! подтверждения, номера процесса или возможности запустить произвольное действие.
use std::{
    hash::{DefaultHasher, Hash, Hasher},
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    path::Path,
    ptr::null,
};

use windows_sys::Win32::{
    Foundation::{ERROR_ALREADY_EXISTS, GetLastError, HWND, WAIT_OBJECT_0},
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
