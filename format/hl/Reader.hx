package format.hl;
import format.hl.Data;

class Reader {

	var version : Int;
	var i : haxe.io.Input;
	var strings : Array<String>;
	var types : Array<HLType>;
	var debugFiles : Array<String>;
	var flags : haxe.EnumFlags<CodeFlag>;
	var args1 : Array<Dynamic>;
	var args2 : Array<Dynamic>;
	var args3 : Array<Dynamic>;
	var args4 : Array<Dynamic>;
	var readCode : Bool;

	public function new( readCode = true ) {
		this.readCode = readCode;
		args1 = [0];
		args2 = [0,0];
		args3 = [0, 0, 0];
		args4 = [0, 0, 0, 0];
	}

	inline function _read() {
		return i.readByte();
	}

	function index() {
		var b = _read();
		if( (b & 0x80) == 0 )
			return b & 0x7F;
		if( (b & 0x40) == 0 ) {
			var v = _read() | ((b & 31) << 8);
			return (b & 0x20) == 0 ? v : -v;
		}
		var c = _read();
		var d = _read();
		var e = _read();
		var v = ((b & 31) << 24) | (c << 16) | (d << 8) | e;
		return (b & 0x20) == 0 ? v : -v;
	}

	function uindex() {
		var v = index();
		if( v < 0 ) throw "Expected uindex but got " + v;
		return v;
	}

	function readStrings(n) {
		var size = i.readInt32();
		var data = i.read(size);
		var out = [];
		var pos = 0;
		for( _ in 0...n ) {
			var sz = uindex();
			var str = data.getString(pos, sz);
			pos += sz + 1;
			out.push(str);
		}
		return out;
	}

	function getString() {
		var i = index();
		var s = strings[i];
		if( s == null ) throw "No string @" + i;
		return s;
	}

	function getOptString() {
		var i = uindex();
		return i == 0 ? null : strings[i - 1];
	}

	function getType() {
		var i = index();
		var t = types[i];
		if( t == null ) throw "No type @" + i;
		return t;
	}

	function readType() {
		switch( _read() ) {
		case 0:
			return HVoid;
		case 1:
			return HUi8;
		case 2:
			return HUi16;
		case 3:
			return HI32;
		case 4:
			return HI64;
		case 5:
			return HF32;
		case 6:
			return HF64;
		case 7:
			return HBool;
		case 8:
			return HBytes;
		case 9:
			return HDyn;
		case 10:
			return HFun({ args : [for( i in 0..._read() ) HAt(uindex())], ret : HAt(uindex()) });
		case 11:
			return HObj(readProto());
		case 12:
			return HArray;
		case 13:
			return HType;
		case 14:
			return HRef(getType());
		case 15:
			return HVirtual([for( i in 0...uindex() ) { name : getString(), t : HAt(uindex()) }]);
		case 16:
			return HDynObj;
		case 17:
			return HAbstract(getString());
		case 18:
			var name = getString();
			var global = uindex() - 1;
			var constructs = [for( i in 0...uindex() ) {
				var name = getString();
				var params = [for( i in 0...uindex() ) HAt(uindex())];
				var paramNames = version >= 7 && params.length > 0 ? [for( p in params ) getOptString()] : null;
				{ name : name, params : params, paramNames : paramNames };
			}];
			if( name == strings[0] && constructs.length == 1 && constructs[0].name == strings[0] ) {
				// fake enum (closure context)
				name = null;
				constructs[0].name = "";
			}
			return HEnum({
				name : name,
				globalValue : global < 0 ? null : global,
				constructs : constructs,
			});
		case 19:
			return HNull(getType());
		case 20:
			return HMethod({ args : [for( i in 0..._read() ) HAt(uindex())], ret : HAt(uindex()) });
		case 21:
			return HStruct(readProto());
		case 22:
			return HPacked({ v : HAt(uindex()) });
		case 23:
			return HGUID;
		case x:
			throw "Unsupported type value " + x;
		}
	}

	function readProto() {
		var p : ObjPrototype = {
			name : getString(),
			tsuper : null,
			fields : null,
			proto : null,
			bindings : null,
			globalValue : null,
		};
		var sup = index();
		if( sup >= 0 ) {
			p.tsuper = types[sup];
			if( p.tsuper == null ) throw "assert";
		}
		p.globalValue = uindex() - 1;
		if( p.globalValue < 0 ) p.globalValue = null;
		var nfields = uindex();
		var nproto = uindex();
		var nbindings = uindex();
		p.fields = [for( i in 0...nfields ) { name : getString(), t : HAt(uindex()) }];
		p.proto = [for( i in 0...nproto ) { name : getString(), findex : uindex(), pindex : index() }];
		p.bindings = [for( i in 0...nbindings ) { fid : uindex(), mid : uindex() }];
		return p;
	}

	function fixType( t : HLType ) {
		switch( t ) {
		case HAt(i):
			return types[i];
		default:
			return t;
		}
	}

	function readFunction() : HLFunction {
		var t = getType();
		var idx = uindex();
		var nregs = uindex();
		var nops = uindex();
		var regs = [for( i in 0...nregs ) getType()];
		var ops = readCode ? [for( i in 0...nops ) readOp()] : skipOps(nops);
		var localName = version >= 7 ? getOptString() : null;
		var debug = readDebug(nops);
		var assigns = flags.has(HasDebug) && version >= 3 ? [for( i in 0...uindex() ) { varName : uindex(), position : index() - 1, scopeEnd : version >= 6 ? index() - 1 : -1 }] : [];
		return {
			t : t,
			findex : idx,
			regs : regs,
			ops : ops,
			debug : debug,
			assigns : assigns,
			localName : localName,
		};
	}

	function skipOps(nops) : Array<Opcode> {
		for( i in 0...nops ) {
			var op = _read();
			var args = OP_ARGS[op];
			if( args < 0 ) {
				switch( op ) {
				case 29, 30, 31, 32, 90, 102:
					index();
					index();
					for( i in 0...uindex() ) index();
				case 70:
					// OSwitch
					uindex();
					for( i in 0...uindex() ) uindex();
					uindex();
				default:
					throw "Don't know how to handle opcode " + op + "("+Type.getEnumConstructs(Opcode)[op]+")";
				}
			} else {
				for( i in 0...args )
					index();
			}
		}
		return null;
	}

	function readOp() {
		var op = _read();
		var args = OP_ARGS[op];
		switch( args ) {
		case -1:
			switch( op ) {
			case 29, 30, 31, 32, 90, 102:
				args3[0] = index();
				args3[1] = index();
				args3[2] = [for( i in 0...uindex() ) index()];
				return Type.createEnumIndex(Opcode, op, args3);
			case 70:
				// OSwitch
				args3[0] = uindex();
				args3[1] = [for( i in 0...uindex() ) uindex()];
				args3[2] = uindex();
				return Type.createEnumIndex(Opcode, op, args3);
			default:
				throw "Don't know how to handle opcode " + op + "("+Type.getEnumConstructs(Opcode)[op]+")";
			}
		case 1:
			args1[0] = index();
			return Type.createEnumIndex(Opcode, op, args1);
		case 2:
			args2[0] = index();
			args2[1] = index();
			return Type.createEnumIndex(Opcode, op, args2);
		case 3:
			args3[0] = index();
			args3[1] = index();
			args3[2] = index();
			return Type.createEnumIndex(Opcode, op, args3);
		case 4:
			args4[0] = index();
			args4[1] = index();
			args4[2] = index();
			args4[3] = index();
			return Type.createEnumIndex(Opcode, op, args4);
		default:
			return Type.createEnumIndex(Opcode, op, [for( i in 0...args ) index()]);
		}
	}

	function readDebug( nops ) {
		if( !flags.has(HasDebug) )
			return null;
		var curfile = -1, curline = 0;
		var debug = [];
		var i = 0;
		while( i < nops ) {
			var c = _read();
			if( (c & 1) != 0 ) {
				c >>= 1;
				curfile = (c << 8) | _read();
				if( curfile >= debugFiles.length )
					throw "Invalid debug file";
			} else if( (c & 2) != 0 ) {
				var delta = c >> 6;
				var count = (c >> 2) & 15;
				if( i + count > nops )
					throw "Outside range";
				while( count-- > 0 ) {
					debug[i<<1] = curfile;
					debug[(i<<1)|1] = curline;
					i++;
				}
				curline += delta;
			} else if( (c & 4) != 0 ) {
				curline += c >> 3;
				debug[i<<1] = curfile;
				debug[(i<<1)|1] = curline;
				i++;
			} else {
				var b2 = _read();
				var b3 = _read();
				curline = (c >> 3) | (b2 << 5) | (b3 << 13);
				debug[i<<1] = curfile;
				debug[(i<<1)|1] = curline;
				i++;
			}
		}
		return debug;
	}

	public function read( i : haxe.io.Input ) : Data {
		this.i = i;
		if( i.readString(3) != "HLB" )
			throw "Invalid HL file";
		version = _read();
		if( version <= 1 || version > 7 )
			throw "HL Version " + version + " is not supported";
		var fileSize : Null<Int> = null, buildId = null;
		if( version >= 7 ) {
			fileSize = i.readInt32();
			buildId = i.read(16);
		}
		flags = haxe.EnumFlags.ofInt(uindex());
		var nints = uindex();
		var nfloats = uindex();
		var nstrings = uindex();
		var nbytes = version >= 5 ? uindex() : 0;
		var ntypes = uindex();
		var nglobals = uindex();
		var nnatives = uindex();
		var nfunctions = uindex();
		var nconstants = version >= 4 ? uindex() : 0;
		var entryPoint = uindex();
		var ints = [for( _ in 0...nints ) i.readInt32()];
		var floats = [for( _ in 0...nfloats ) i.readDouble()];
		strings = readStrings(nstrings);
		var bytes = null, bytesPos = null;
		if( version >= 5 ) {
			bytes = i.read(i.readInt32());
			bytesPos = [for( _ in 0...nbytes ) uindex()];
		}
		debugFiles = null;
		if( flags.has(HasDebug) )
			debugFiles = readStrings(uindex());
		types = [];
		for( i in 0...ntypes )
			types[i] = readType();
		for( i in 0...ntypes )
			switch( types[i] ) {
			case HFun(f), HMethod(f):
				for( i in 0...f.args.length ) f.args[i] = fixType(f.args[i]);
				f.ret = fixType(f.ret);
			case HObj(p), HStruct(p):
				for( f in p.fields )
					f.t = fixType(f.t);
			case HVirtual(fl):
				for( f in fl )
					f.t = fixType(f.t);
			case HEnum(e):
				for( c in e.constructs )
					for( i in 0...c.params.length )
						c.params[i] = fixType(c.params[i]);
			case HPacked(t):
				t.v = fixType(t.v);
			default:
			}
		return {
			version : version,
			fileSize : fileSize,
			buildId : buildId,
			flags : flags,
			ints : ints,
			floats : floats,
			strings : strings,
			bytes : bytes,
			bytesPos : bytesPos,
			debugFiles : debugFiles,
			types : types,
			entryPoint : entryPoint,
			globals : [for( i in 0...nglobals ) getType()],
			natives : [for( i in 0...nnatives ) { lib : getString(), name : getString(), t : getType(), findex : uindex() }],
			functions : [for( i in 0...nfunctions ) readFunction()],
			constants : [for( i in 0...nconstants ) { global : uindex(), fields : [for( i in 0...uindex() ) uindex()] }],
		};
	}


	static var OP_ARGS = [
		// OMov
		2,
		2,
		2,
		2,
		2,
		2,
		1,
		// OAdd
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		// ONeg
		2,
		2,
		1,
		1,
		// OCall0
		2,
		3,
		4,
		5,
		6,
		-1,
		-1,
		-1,
		-1,
		// OStaticClosure
		2,
		3,
		3,
		// OGetGlobal
		2,
		2,
		3,
		3,
		2,
		2,
		3,
		3,
		// OJTrue
		2,
		2,
		2,
		2,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		1,
		// OToDyn
		2,
		2,
		2,
		2,
		2,
		2,
		2,
		// OLabel
		0,
		1,
		1,
		1,
		-1,
		1,
		2,
		1,
		// OGetUI8
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		3,
		// ONew
		1,
		2,
		2,
		2,
		2,
		// ORef
		2,
		2,
		2,
		// OMakeEnum
		-1,
		2,
		2,
		4,
		3,
		// OAssert
		0,
		2,
		3,
		0,
		3,
		3,
		1,
		-1,
	];

}
