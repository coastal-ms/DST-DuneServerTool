using System.Drawing;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;

// Offline renderer. Input is a local UIMap export, never a running server.
class Terrain
{
    const int N=16384, T=256;
    const float Pixels=N/2438400f;
    static readonly ParallelOptions Jobs=new(){MaxDegreeOfParallelism=8};
    static readonly float[] Z=new float[N*N];
    static readonly byte[] Sand=new byte[1024*1024];
    static readonly Dictionary<string,(Vector3[],int[])> Meshes=new();

    [DllImport("libwebp", CallingConvention=CallingConvention.Cdecl)]
    static extern nuint WebPEncodeRGB(byte[] rgb,int width,int height,int stride,float quality,out IntPtr data);
    [DllImport("libwebp", CallingConvention=CallingConvention.Cdecl)]
    static extern void WebPFree(IntPtr data);

    static Vector3 XYZ(JsonElement v)=>new(v.GetProperty("X").GetSingle(),v.GetProperty("Y").GetSingle(),v.GetProperty("Z").GetSingle());

    static (Vector3[],int[]) Mesh(string root,string name)
    {
        if(Meshes.TryGetValue(name,out var entry))return entry;
        if(Path.GetFileName(name)!=name)throw new InvalidDataException();
        using var f=new BinaryReader(File.OpenRead(Path.Combine(root,name+".bin")));
        var points=new Vector3[f.ReadInt32()];
        var faces=new int[f.ReadInt32()];
        f.BaseStream.ReadExactly(MemoryMarshal.AsBytes(points.AsSpan()));
        f.BaseStream.ReadExactly(MemoryMarshal.AsBytes(faces.AsSpan()));
        return Meshes[name]=(points,faces);
    }

    static long Raster(string root,int seed)
    {
        Array.Fill(Z,float.NegativeInfinity);
        using var scene=JsonDocument.Parse(File.ReadAllBytes(Path.Combine(root,$"layout-{seed}.json")));
        long triangles=0;
        foreach(var row in scene.RootElement.EnumerateArray())
        {
            var (points,faces)=Mesh(root,row.GetProperty("mesh").GetString()!);
            var v=new Vector3[points.Length];
            foreach(var instance in row.GetProperty("instances").EnumerateArray())
            {
                var q=instance.GetProperty("Rotation");
                var rot=Quaternion.Normalize(new Quaternion(XYZ(q),q.GetProperty("W").GetSingle()));
                var pos=XYZ(instance.GetProperty("Translation"));
                var scale=XYZ(instance.GetProperty("Scale3D"))*Pixels;
                var offset=(pos+new Vector3(1270000,1270000,0))*Pixels-new Vector3(.5f,.5f,0);
                for(int i=0;i<v.Length;i++)v[i]=Vector3.Transform(points[i]*scale,rot)+offset;
                triangles+=faces.Length/3;
                for(int i=0;i<faces.Length;i+=3)Triangle(v[faces[i]],v[faces[i+1]],v[faces[i+2]]);
            }
        }
        return triangles;
    }

    static void Triangle(Vector3 a,Vector3 b,Vector3 c)
    {
        var lo=Vector3.Min(a,Vector3.Min(b,c));
        var hi=Vector3.Max(a,Vector3.Max(b,c));
        int x0=Math.Max(0,(int)MathF.Ceiling(lo.X)),x1=Math.Min(N-1,(int)MathF.Floor(hi.X));
        int y0=Math.Max(0,(int)MathF.Ceiling(lo.Y)),y1=Math.Min(N-1,(int)MathF.Floor(hi.Y));
        if(x1<x0||y1<y0)return;
        b-=a;c-=a;
        float det=b.X*c.Y-c.X*b.Y;
        if(Math.Abs(det)<1e-8f)return;
        float inv=1/det;
        for(int y=y0;y<=y1;y++)
        for(int x=x0;x<=x1;x++){
            float u=((x-a.X)*c.Y-(y-a.Y)*c.X)*inv;
            float w=((y-a.Y)*b.X-(x-a.X)*b.Y)*inv;
            if(u<0||w<0||u+w>1.000001f)continue;
            int p=y*N+x;
            Z[p]=Math.Max(Z[p],a.Z+b.Z*u+c.Z*w);
        }
    }

    static byte Byte(float value)=>(byte)Math.Clamp((int)(value+.5f),0,255);
    static float Slope(float a,float b,float z)=>Math.Clamp(((float.IsFinite(a)?a:z-3)-(float.IsFinite(b)?b:z-3))*.5f,-4,4);
    static byte[] Shade()
    {
        var rgb=new byte[3*N*N];
        // A directional horizon sweep, one independent diagonal per ray.
        Parallel.For(0,N+N/2,Jobs,start=>{
            float horizon=0;
            for(int y=0;y<N;y++){
                int x=start-y/2;
                if(x>=N)continue;
                if(x<0)break;
                int i=y*N+x,k=i*3;
                float z=Z[i];
                bool rock=float.IsFinite(z);
                float h=rock?Math.Max(1,z):0;
                float shadow=Math.Clamp((horizon-h)*.5f,0,1);
                horizon=Math.Max(horizon,h)-.95f;
                float grain=Sand[(y&1023)*1024+(x&1023)]-158;
                float r=221+grain*.54f,g=165+grain*.5f,b=116+grain*.42f;
                if(rock){
                    float dx=Slope(Z[x==N-1?i:i+1],Z[x==0?i:i-1],z);
                    float dy=Slope(Z[y==N-1?i:i+N],Z[y==0?i:i-N],z);
                    float light=Math.Clamp((.95f-.5f*dx+dy)/MathF.Sqrt(2.1525f*(1+dx*dx+dy*dy)),0,1);
                    float f=.48f+.64f*light+Math.Min(h/900,.12f);
                    // Darken only the original rock material by 15% at every zoom.
                    f*=.85f;
                    r=(198+grain*.22f)*f;g=(139+grain*.2f)*f;b=(87+grain*.18f)*f;
                }
                rgb[k]=Byte(r*(1-.50f*shadow));
                rgb[k+1]=Byte(g*(1-.58f*shadow));
                rgb[k+2]=Byte(b*(1-.57f*shadow));
            }
        });
        return rgb;
    }
    static byte[] Half(byte[] src,int side)
    {
        int n=side/2;
        var dst=new byte[n*n*3];
        Parallel.For(0,n,Jobs,y=>{
            for(int x=0;x<n;x++){
                int p=6*(y*side+x),q=p+side*3;
                for(int c=0;c<3;c++)dst[3*(y*n+x)+c]=(byte)((src[p+c]+src[p+c+3]+src[q+c]+src[q+c+3]+2)/4);
            }
        });
        return dst;
    }

    static byte[] Encode(byte[] bytes,int side=T)
    {
        int size=checked((int)WebPEncodeRGB(bytes,side,side,side*3,89,out var ptr));
        if(size==0)throw new InvalidDataException("WebP failure");
        try{
            var result=new byte[size];
            Marshal.Copy(ptr,result,0,size);
            return result;
        }finally{WebPFree(ptr);}
    }

    // Row-major tile index, 7 levels, little endian offset/length pairs.
    static void Pack(byte[] pixels,int seed,string path)
    {
        using var f=new BinaryWriter(File.Create(path));
        f.Write("DST1"u8);f.Write(seed);
        var index=new (int offset,int size)[5461];
        f.Seek(8+index.Length*8,SeekOrigin.Begin);
        var offsets=new Dictionary<string,(int,int)>();
        for(int z=6;z>=0;z--){
            int n=1<<z,side=n*T;
            // Ship the same terrain when the viewer falls back to a single image.
            if(side==4096)File.WriteAllBytes(Path.Combine(Path.GetDirectoryName(path)!, $"dd-layout-{seed}.webp"),Encode(pixels,side));
            var keys=new string[n*n];
            var unique=new System.Collections.Concurrent.ConcurrentDictionary<string,Lazy<byte[]>>();
            Parallel.For(0,n*n,Jobs,t=>{
                var tile=new byte[T*T*3];
                for(int y=0;y<T;y++)Buffer.BlockCopy(pixels,3*((t/n*T+y)*side+t%n*T),tile,y*T*3,T*3);
                var key=keys[t]=Convert.ToHexString(SHA256.HashData(tile));
                _=unique.GetOrAdd(key,_=>new Lazy<byte[]>(()=>Encode(tile))).Value;
            });
            for(int t=0;t<keys.Length;t++){
                var key=keys[t];
                if(!offsets.TryGetValue(key,out var entry)){
                    var bytes=unique[key].Value;
                    entry=offsets[key]=(checked((int)f.BaseStream.Position),bytes.Length);
                    f.Write(bytes);
                }
                index[(n*n-1)/3+t]=entry;
            }
            if(z>0)pixels=Half(pixels,side);
        }
        f.Seek(8,SeekOrigin.Begin);
        foreach(var entry in index){f.Write(entry.offset);f.Write(entry.size);}
        Console.WriteLine($"layout {seed}: {offsets.Count} unique / {index.Length} tiles, {f.BaseStream.Length} bytes");
    }

    static void Main(string[] args)
    {
        if(args.Length!=5)throw new ArgumentException("geometry-folder libwebp.dll output-folder first-seed last-seed");
        string root=args[0];
        var lib=NativeLibrary.Load(Path.GetFullPath(args[1]));
        NativeLibrary.SetDllImportResolver(typeof(Terrain).Assembly,(name,_,_)=>name=="libwebp"?lib:IntPtr.Zero);
        Directory.CreateDirectory(args[2]);
        using var sand=new Bitmap(Path.Combine(root,"sand.png"));
        for(int i=0;i<Sand.Length;i++)Sand[i]=sand.GetPixel(i%1024,i/1024).R;
        for(int seed=int.Parse(args[3]);seed<=int.Parse(args[4]);seed++){
            var sw=System.Diagnostics.Stopwatch.StartNew();
            Console.WriteLine($"layout {seed}: {Raster(root,seed)} triangles in {sw.Elapsed}");
            var path=Path.Combine(args[2],$"dd-{seed}.dstmap");
            Pack(Shade(),seed,path+".tmp");
            File.Move(path+".tmp",path,true);
            Console.WriteLine(sw.Elapsed);
        }
    }
}
