"""Keep raw native errors on the private PC; return only stage and category to phones."""
from contextlib import contextmanager


class ProcessingError(RuntimeError):
    def __init__(self, stage, cause):
        self.stage = stage
        text = str(cause).lower()
        if any(word in text for word in ('out of memory', 'failed to allocate', 'cudaerrormemoryallocation', 'allocat', 'memoryerror')) or isinstance(cause, MemoryError):
            category = '内存或显存分配失败'
        elif any(word in text for word in ('cuda', 'cudnn', 'cublas')):
            category = 'CUDA 推理失败'
        elif isinstance(cause, FileNotFoundError):
            category = '所需程序或文件不存在'
        elif isinstance(cause, BrokenPipeError):
            category = '编码器管道已关闭'
        else:
            category = type(cause).__name__
        super().__init__(f'{stage}失败：{category}。电脑任务目录 error.log 有完整原因；FFmpeg 另见 probe/decode/encode/mux.log。已完成分段保留')


@contextmanager
def stage(name):
    try:
        yield
    except ProcessingError:
        raise
    except Exception as error:
        raise ProcessingError(name, error) from error


def call(name, function, *args):
    with stage(name):
        return function(*args)
