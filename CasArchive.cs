using System;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Security.Cryptography;
using System.Runtime.InteropServices;

// CAS1: 32-byte MAC over magic, salt, IV and ciphertext. Verify on the
// same locked handle before decrypting. No plaintext temporary archive.
public static class CasArchive {
    const int BufferSize = 262144;
    static readonly byte[] Magic = Encoding.ASCII.GetBytes("CAS1");

    [DllImport("bcrypt.dll", CharSet=CharSet.Unicode)]
    static extern int BCryptOpenAlgorithmProvider(out IntPtr h, string name, string impl, int flags);
    [DllImport("bcrypt.dll")]
    static extern int BCryptDeriveKeyPBKDF2(IntPtr h, byte[] password, int pn, byte[] salt, int sn,
        ulong iterations, byte[] output, int size, int flags);
    [DllImport("bcrypt.dll")]
    static extern int BCryptCloseAlgorithmProvider(IntPtr h, int flags);

    static HMACSHA256 Keys(Aes aes, string password, byte[] salt) {
        byte[] p = Encoding.UTF8.GetBytes(password), keys = new byte[64];
        IntPtr h = IntPtr.Zero;
        try {
            if (BCryptOpenAlgorithmProvider(out h,"SHA256",null,8)!=0 ||
                BCryptDeriveKeyPBKDF2(h,p,p.Length,salt,salt.Length,600000,keys,64,0)!=0)
                throw new CryptographicException();
            byte[] k = new byte[32];
            Buffer.BlockCopy(keys,0,k,0,32);
            aes.Key=k;
            Buffer.BlockCopy(keys,32,k,0,32);
            var mac=new HMACSHA256(k);
            Array.Clear(k,0,k.Length);
            return mac;
        } finally {
            if(h!=IntPtr.Zero) BCryptCloseAlgorithmProvider(h,0);
            Array.Clear(keys,0,keys.Length);
            Array.Clear(p,0,p.Length);
        }
    }

    static byte[] Hash(FileStream f, HMACSHA256 mac, Action pulse) {
        f.Position=32;
        var buf=new byte[BufferSize];
        int n;
        while((n=f.Read(buf,0,buf.Length))>0) {
            mac.TransformBlock(buf,0,n,buf,0);
            pulse();
        }
        mac.TransformFinalBlock(buf,0,0);
        return mac.Hash;
    }

    public static void Write(string file, string password, Action<BinaryWriter> pack, Action pulse) {
        var salt=new byte[16];
        using(var rng=RandomNumberGenerator.Create()) rng.GetBytes(salt);
        using(var aes=Aes.Create())
        using(var mac=Keys(aes,password,salt))
        using(var f=new FileStream(file,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.None)) {
            f.Position=32;
            f.Write(Magic,0,4);
            f.Write(salt,0,16);
            f.Write(aes.IV,0,16);
            using(var crypt=new CryptoStream(f,aes.CreateEncryptor(),CryptoStreamMode.Write,true))
            using(var zip=new GZipStream(crypt,CompressionLevel.Fastest))
            using(var output=new BinaryWriter(zip,Encoding.UTF8)) pack(output);
            var tag=Hash(f,mac,pulse);
            f.Position=0;
            f.Write(tag,0,tag.Length);
            f.Flush(true);
        }
    }

    public static void Read(string file, string password, Action<BinaryReader> unpack, Action pulse) {
        using(var f=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read))
        using(var header=new BinaryReader(f))
        using(var aes=Aes.Create()) {
            if(f.Length<84) throw new InvalidDataException();
            byte[] expected=header.ReadBytes(32);
            if(Encoding.ASCII.GetString(header.ReadBytes(4))!="CAS1") throw new InvalidDataException();
            using(var mac=Keys(aes,password,header.ReadBytes(16))) {
                aes.IV=header.ReadBytes(16);
                var actual=Hash(f,mac,pulse);
                int diff=0;
                for(int i=0;i<32;i++) diff|=expected[i]^actual[i];
                if(diff!=0) throw new InvalidDataException("CAS_BAD_MAC");
            }
            if(unpack==null) return;
            f.Position=68;
            using(var crypt=new CryptoStream(f,aes.CreateDecryptor(),CryptoStreamMode.Read))
            using(var zip=new GZipStream(crypt,CompressionMode.Decompress))
            using(var input=new BinaryReader(zip,Encoding.UTF8)) {
                unpack(input);
                if(zip.ReadByte()!=-1) throw new InvalidDataException();
            }
        }
    }

    public static void Copy(Stream input, Stream output, long size, Action pulse) {
        if(size<0) throw new InvalidDataException();
        var buf=new byte[BufferSize];
        while(size>0) {
            int n=input.Read(buf,0,(int)Math.Min(size,buf.Length));
            if(n<=0) throw new EndOfStreamException();
            output.Write(buf,0,n);
            size-=n;
            pulse();
        }
    }

    // Only operate on a newly restored, private copy. Opening it also replays
    // committed WAL transactions before rewriting absolute transcript paths.
    [DllImport("winsqlite3.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern int sqlite3_open16(string path,out IntPtr db);
    [DllImport("winsqlite3.dll")]
    static extern int sqlite3_exec(IntPtr db,byte[] sql,IntPtr callback,IntPtr arg,IntPtr error);
    [DllImport("winsqlite3.dll")]
    static extern int sqlite3_close(IntPtr db);

    public static void Rebase(string dbFile,string from,string to) {
        if(!File.Exists(dbFile)) throw new FileNotFoundException();
        IntPtr db;
        int result=sqlite3_open16(dbFile,out db);
        try {
            if(result!=0) throw new InvalidDataException("CAS_DB");
            string prefix="'"+from.TrimEnd('\\').Replace("'","''")+"\\'";
            string target="'"+to.Replace("'","''")+"\\'";
            string sql="PRAGMA trusted_schema=OFF; BEGIN IMMEDIATE; ";
            foreach(string extra in new string[]{"", @"\\?\"}) {
                string p="'"+extra+"' || "+prefix;
                sql+="UPDATE threads SET rollout_path="+target+" || substr(rollout_path,length("+p+")+1) "+
                     "WHERE substr(rollout_path,1,length("+p+"))=("+p+") COLLATE NOCASE; ";
            }
            sql+="COMMIT;";
            if(sqlite3_exec(db,Encoding.UTF8.GetBytes(sql+"\0"),IntPtr.Zero,IntPtr.Zero,IntPtr.Zero)!=0)
                throw new InvalidDataException("CAS_DB");
        } finally { if(db!=IntPtr.Zero) sqlite3_close(db); }
    }
}
