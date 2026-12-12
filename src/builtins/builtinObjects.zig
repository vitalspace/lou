const Types = @import("../types/types.zig");
const iterator = @import("./iterator.zig");
const atomics = @import("./atomics.zig");
const CONSOLE_OBJECT = @import("./console/console.zig").CONSOLE_OBJECT;
const ARRAY_OBJECT = @import("./array/array.zig").ARRAY_OBJECT;
const FUNCTION_OBJECT = @import("./function.zig").FUNCTION_OBJECT;
const MATH_OBJECT = @import("./math/math.zig").MATH_OBJECT;
const STRING_OBJECT = @import("./string/string.zig").STRING_OBJECT;
const SET_OBJECT = @import("./set/set.zig").SET_OBJECT;
const MAP_OBJECT = @import("./map/map.zig").MAP_OBJECT;
const OBJECT_OBJECT = @import("./object/object.zig").OBJECT_OBJECT;
const BOOLEAN_OBJECT = @import("./boolean/boolean.zig").BOOLEAN_OBJECT;
const BIGINT_OBJECT = @import("./bigint/bigint.zig").BIGINT_OBJECT;
const DATE_OBJECT = @import("./date/date.zig").DATE_OBJECT;
const DISPOSABLE_STACK_OBJECT = @import("./disposable/disposable.zig").DISPOSABLE_STACK_OBJECT;
const ASYNC_DISPOSABLE_STACK_OBJECT = @import("./disposable/disposable.zig").ASYNC_DISPOSABLE_STACK_OBJECT;
const ERROR_OBJECT = @import("./error.zig").ERROR_OBJECT;
const SYNTAX_ERROR_OBJECT = @import("./error.zig").SYNTAX_ERROR_OBJECT;
const TYPE_ERROR_OBJECT = @import("./error.zig").TYPE_ERROR_OBJECT;
const RANGE_ERROR_OBJECT = @import("./error.zig").RANGE_ERROR_OBJECT;
const REFERENCE_ERROR_OBJECT = @import("./error.zig").REFERENCE_ERROR_OBJECT;
const EVAL_ERROR_OBJECT = @import("./error.zig").EVAL_ERROR_OBJECT;
const URI_ERROR_OBJECT = @import("./error.zig").URI_ERROR_OBJECT;
const AGGREGATE_ERROR_OBJECT = @import("./error.zig").AGGREGATE_ERROR_OBJECT;
const SUPPRESSED_ERROR_OBJECT = @import("./error.zig").SUPPRESSED_ERROR_OBJECT;
const FINALIZATION_REGISTRY_OBJECT = @import("./finalization-registry.zig").FINALIZATION_REGISTRY_OBJECT;
const WEAKREF_OBJECT = @import("./weakref.zig").WEAKREF_OBJECT;
const WEAKMAP_OBJECT = @import("./weak/weakmap.zig").WEAKMAP_OBJECT;
const WEAKSET_OBJECT = @import("./weak/weakset.zig").WEAKSET_OBJECT;
const PROMISE_OBJECT = @import("./promise/promise.zig").PROMISE_OBJECT;
const REFLECT_OBJECT = @import("./reflect/reflect.zig").REFLECT_OBJECT;
const JSON_OBJECT = @import("./json/json.zig").JSON_OBJECT;
const intl = @import("./intl/intl.zig");
const stream = @import("./stream.zig");
const http = @import("./http.zig");
const webSocket = @import("./web_socket.zig");
const webUrl = @import("./web_url.zig");
const webText = @import("./web_text.zig");
const webAbort = @import("./web_abort.zig");
const webBlob = @import("./web_blob.zig");
const NUMBER_OBJECT = @import("./number/number_object.zig").NUMBER_OBJECT;
const REGEXP_OBJECT = @import("./regex/regexp.zig").REGEXP_OBJECT;
const PROXY_OBJECT = @import("./proxy.zig").PROXY_OBJECT;
const SYMBOL_OBJECT = @import("./symbol.zig").SYMBOL_OBJECT;
const OBJECT_PROTO_ACCESSORS = @import("./object/prototype.zig").OBJECT_PROTO_ACCESSORS;
const typed = @import("./typedarray.zig");
const temporal = @import("./temporal.zig");
const platform = @import("../platform.zig");
const eventLoop = @import("../event_loop.zig");
const PATH_OBJECT = @import("./path.zig").PATH_OBJECT;
const OS_OBJECT = @import("./os.zig").OS_OBJECT;
const FS_OBJECT = @import("./fs.zig").FS_OBJECT;
const FS_CONSTANTS_OBJECT = @import("./fs.zig").FS_CONSTANTS_OBJECT;
const EVENT_EMITTER_OBJECT = @import("./events.zig").EVENT_EMITTER_OBJECT;
const CRYPTO_OBJECT = @import("./web_crypto.zig").CRYPTO_OBJECT;
const SUBTLE_OBJECT = @import("./web_crypto.zig").SUBTLE_OBJECT;
const HEADERS_OBJECT = @import("./web_fetch.zig").HEADERS_OBJECT;
const REQUEST_OBJECT = @import("./web_fetch.zig").REQUEST_OBJECT;
const RESPONSE_OBJECT = @import("./web_fetch.zig").RESPONSE_OBJECT;
const PERFORMANCE_OBJECT = @import("./web_performance.zig").PERFORMANCE_OBJECT;

pub const BUILTIN_OBJECTS = [_]*const Types.BuiltinObjectImpl{
    &CONSOLE_OBJECT,
    &ARRAY_OBJECT,
    &FUNCTION_OBJECT,
    &MATH_OBJECT,
    &STRING_OBJECT,
    &SET_OBJECT,
    &MAP_OBJECT,
    &OBJECT_OBJECT,
    &BOOLEAN_OBJECT,
    &BIGINT_OBJECT,
    &DATE_OBJECT,
    &DISPOSABLE_STACK_OBJECT,
    &ASYNC_DISPOSABLE_STACK_OBJECT,
    &ERROR_OBJECT,
    &SYNTAX_ERROR_OBJECT,
    &TYPE_ERROR_OBJECT,
    &RANGE_ERROR_OBJECT,
    &REFERENCE_ERROR_OBJECT,
    &EVAL_ERROR_OBJECT,
    &URI_ERROR_OBJECT,
    &AGGREGATE_ERROR_OBJECT,
    &SUPPRESSED_ERROR_OBJECT,
    &FINALIZATION_REGISTRY_OBJECT,
    &WEAKREF_OBJECT,
    &WEAKMAP_OBJECT,
    &WEAKSET_OBJECT,
    &PROMISE_OBJECT,
    &REFLECT_OBJECT,
    &JSON_OBJECT,
    &intl.INTL_OBJECT,
    &intl.NUMBERFORMAT_OBJECT,
    &intl.DATETIMEFORMAT_OBJECT,
    &intl.COLLATOR_OBJECT,
    &intl.PLURALRULES_OBJECT,
    &intl.SEGMENTER_OBJECT,
    &intl.RELATIVETIMEFORMAT_OBJECT,
    &intl.LISTFORMAT_OBJECT,
    &intl.DISPLAYNAMES_OBJECT,
    &intl.LOCALE_OBJECT,
    &intl.DURATIONFORMAT_OBJECT,
    &stream.STREAM_OBJECT,
    &stream.READABLE_OBJECT,
    &stream.WRITABLE_OBJECT,
    &stream.DUPLEX_OBJECT,
    &stream.TRANSFORM_OBJECT,
    &stream.PASSTHROUGH_OBJECT,
    &http.SERVER_OBJECT,
    &http.CLIENTREQUEST_OBJECT,
    &http.INCOMINGMESSAGE_OBJECT,
    &http.SERVERRESPONSE_OBJECT,
    &webSocket.WEBSOCKET_OBJECT,
    &webUrl.URL_OBJECT,
    &webUrl.URLSEARCHPARAMS_OBJECT,
    &webText.TEXTENCODER_OBJECT,
    &webText.TEXTDECODER_OBJECT,
    &webAbort.ABORTCONTROLLER_OBJECT,
    &webAbort.ABORTSIGNAL_OBJECT,
    &webBlob.BLOB_OBJECT,
    &webBlob.FILE_OBJECT,
    &webBlob.FORMDATA_OBJECT,
    &NUMBER_OBJECT,
    &REGEXP_OBJECT,
    &PROXY_OBJECT,
    &SYMBOL_OBJECT,
    &OBJECT_PROTO_ACCESSORS,
    &typed.ARRAYBUFFER_OBJECT,
    &typed.SHARED_ARRAYBUFFER_OBJECT,
    &typed.DATAVIEW_OBJECT,
    &typed.BUFFER_METHODS_OBJECT,
    &typed.DATAVIEW_METHODS_OBJECT,
    &typed.TYPED_ARRAY_METHODS_OBJECT,
    &iterator.ITERATOR_OBJECT,
    &atomics.ATOMICS_OBJECT,
    &typed.INT8ARRAY_OBJECT,
    &typed.UINT8ARRAY_OBJECT,
    &typed.UINT8CLAMPEDARRAY_OBJECT,
    &typed.INT16ARRAY_OBJECT,
    &typed.UINT16ARRAY_OBJECT,
    &typed.INT32ARRAY_OBJECT,
    &typed.UINT32ARRAY_OBJECT,
    &typed.FLOAT32ARRAY_OBJECT,
    &typed.FLOAT64ARRAY_OBJECT,
    &typed.FLOAT16ARRAY_OBJECT,
    &typed.BIGINT64ARRAY_OBJECT,
    &typed.BIGUINT64ARRAY_OBJECT,
    &temporal.TEMPORAL_OBJECT,
    &temporal.PLAIN_DATE_OBJECT,
    &temporal.PLAIN_TIME_OBJECT,
    &temporal.PLAIN_DATE_TIME_OBJECT,
    &temporal.PLAIN_YEAR_MONTH_OBJECT,
    &temporal.PLAIN_MONTH_DAY_OBJECT,
    &temporal.DURATION_OBJECT,
    &temporal.INSTANT_OBJECT,
    &temporal.ZONED_DATE_TIME_OBJECT,
    &temporal.CALENDAR_OBJECT,
    &temporal.TIME_ZONE_OBJECT,
    &temporal.NOW_OBJECT,
    &platform.BUFFER_OBJECT,
    &eventLoop.TIMEOUT_OBJECT,
    &PATH_OBJECT,
    &OS_OBJECT,
    &FS_OBJECT,
    &FS_CONSTANTS_OBJECT,
    &EVENT_EMITTER_OBJECT,
    &CRYPTO_OBJECT,
    &SUBTLE_OBJECT,
    &PERFORMANCE_OBJECT,
    &HEADERS_OBJECT,
    &REQUEST_OBJECT,
    &RESPONSE_OBJECT,
};
