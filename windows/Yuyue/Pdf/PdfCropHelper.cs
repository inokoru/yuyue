using Windows.Data.Pdf;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;
using Windows.UI;

namespace Yuyue.Pdf;

/// <summary>Normalized top-down content region [0, 1] x [0, 1] inside a PDF page.</summary>
public sealed record PdfCropRect(double X, double Y, double W, double H)
{
    public static readonly PdfCropRect Full = new(0.0, 0.0, 1.0, 1.0);

    public double MaxX => Math.Min(1.0, X + W);
    public double MaxY => Math.Min(1.0, Y + H);

    public bool IsFull => X <= 0.002 && Y <= 0.002 && W >= 0.996 && H >= 0.996;

    public PdfCropRect Union(PdfCropRect other)
    {
        double x0 = Math.Min(X, other.X);
        double y0 = Math.Min(Y, other.Y);
        double x1 = Math.Max(MaxX, other.MaxX);
        double y1 = Math.Max(MaxY, other.MaxY);
        return new PdfCropRect(x0, y0, Math.Max(0.01, x1 - x0), Math.Max(0.01, y1 - y0));
    }

    public PdfCropRect ClampedMinimum(double minWidth = 0.42, double minHeight = 0.35)
    {
        if (W >= minWidth && H >= minHeight)
            return W >= 0.97 && H >= 0.97 ? Full : this;
        double x0 = X, x1 = MaxX, y0 = Y, y1 = MaxY;
        if (x1 - x0 < minWidth)
        {
            double cx = (x0 + x1) * 0.5;
            x0 = Math.Max(0.0, cx - minWidth * 0.5);
            x1 = Math.Min(1.0, x0 + minWidth);
            x0 = Math.Max(0.0, x1 - minWidth);
        }
        if (y1 - y0 < minHeight)
        {
            double cy = (y0 + y1) * 0.5;
            y0 = Math.Max(0.0, cy - minHeight * 0.5);
            y1 = Math.Min(1.0, y0 + minHeight);
            y0 = Math.Max(0.0, y1 - minHeight);
        }
        double w = x1 - x0;
        double h = y1 - y0;
        return w >= 0.97 && h >= 0.97 ? Full : new PdfCropRect(x0, y0, w, h);
    }

    /// <summary>Maps a normalized point inside the cropped view [0..1] back to full-page [0..1] space.</summary>
    public (double PageX, double PageY) MapViewToPage(double viewX, double viewY) =>
        (Math.Clamp(X + Math.Clamp(viewX, 0.0, 1.0) * W, 0.0, 1.0),
         Math.Clamp(Y + Math.Clamp(viewY, 0.0, 1.0) * H, 0.0, 1.0));

    /// <summary>Maps a full-page normalized line rect into cropped-view [0..1] space, or null if outside.</summary>
    public PdfLineRect? MapLineRectToView(PdfLineRect rect)
    {
        if (IsFull) return rect;
        double x0 = Math.Clamp((rect.X - X) / Math.Max(0.001, W), 0.0, 1.0);
        double y0 = Math.Clamp((rect.Y - Y) / Math.Max(0.001, H), 0.0, 1.0);
        double x1 = Math.Clamp((rect.X + rect.W - X) / Math.Max(0.001, W), 0.0, 1.0);
        double y1 = Math.Clamp((rect.Y + rect.H - Y) / Math.Max(0.001, H), 0.0, 1.0);
        if (x1 <= x0 + 0.0005 || y1 <= y0 + 0.0005) return null;
        return new PdfLineRect(x0, y0, x1 - x0, y1 - y0);
    }
}

/// <summary>Sampled odd/even margin crop plan for a PDF document, plus per-page overrides.</summary>
public sealed class PdfCropPlan
{
    public static readonly PdfCropPlan Identity = new(PdfCropRect.Full, PdfCropRect.Full, new Dictionary<int, PdfCropRect>());

    public PdfCropRect Even { get; }
    public PdfCropRect Odd { get; }
    private readonly Dictionary<int, PdfCropRect> _perPage;

    public PdfCropPlan(PdfCropRect even, PdfCropRect odd, Dictionary<int, PdfCropRect> perPage)
    {
        Even = even;
        Odd = odd;
        _perPage = perPage;
    }

    public PdfCropRect RectFor(int pageIndex)
    {
        if (_perPage.TryGetValue(pageIndex, out var exact))
            return exact;
        return (pageIndex & 1) == 0 ? Even : Odd;
    }

    public bool TryGetVerified(int pageIndex, out PdfCropRect rect) => _perPage.TryGetValue(pageIndex, out rect!);

    public void SetVerified(int pageIndex, PdfCropRect rect) => _perPage[pageIndex] = rect;
}

/// <summary>Automatic white-margin detection for both text-based and scanned PDFs.</summary>
public static class PdfCropHelper
{
    /// <summary>
    /// Detects the tight padded content rectangle in a BGRA8 pixel buffer.
    /// Returns null when a page is blank or too sparse; returns <see cref="PdfCropRect.Full"/>
    /// when a page is dark, full-bleed, or already fills the page.
    /// </summary>
    public static PdfCropRect? DetectBoundsBgra(byte[] bgra, int width, int height)
    {
        if (width < 16 || height < 16 || bgra.Length < width * height * 4)
            return PdfCropRect.Full;

        int inset = Math.Max(1, Math.Min(width, height) / 40);
        var ringB = new List<byte>((width + height) * 2);
        var ringG = new List<byte>((width + height) * 2);
        var ringR = new List<byte>((width + height) * 2);

        void Sample(int x, int y)
        {
            int off = (y * width + x) * 4;
            ringB.Add(bgra[off]);
            ringG.Add(bgra[off + 1]);
            ringR.Add(bgra[off + 2]);
        }

        int topRow = inset;
        int botRow = height - 1 - inset;
        for (int x = inset; x <= width - 1 - inset; x += 2)
        {
            Sample(x, topRow);
            Sample(x, botRow);
        }
        int leftCol = inset;
        int rightCol = width - 1 - inset;
        for (int y = inset; y <= height - 1 - inset; y += 2)
        {
            Sample(leftCol, y);
            Sample(rightCol, y);
        }
        if (ringR.Count == 0) return PdfCropRect.Full;

        ringB.Sort();
        ringG.Sort();
        ringR.Sort();
        int p75 = Math.Min(ringR.Count - 1, (ringR.Count * 3) / 4);
        int bgB = ringB[p75];
        int bgG = ringG[p75];
        int bgR = ringR[p75];

        int bgLuma = (bgR * 299 + bgG * 587 + bgB * 114) / 1000;
        if (bgLuma < 170) return PdfCropRect.Full;

        int bgMatches = 0;
        for (int i = 0; i < ringR.Count; i++)
        {
            int db = Math.Abs(ringB[i] - bgB);
            int dg = Math.Abs(ringG[i] - bgG);
            int dr = Math.Abs(ringR[i] - bgR);
            if (Math.Max(dr, Math.Max(dg, db)) <= 28) bgMatches++;
        }
        if ((double)bgMatches / ringR.Count < 0.45) return PdfCropRect.Full;

        int edgeGuard = Math.Max(1, Math.Min(width, height) / 80);
        int xStart = edgeGuard;
        int xEnd = width - 1 - edgeGuard;
        int yStart = edgeGuard;
        int yEnd = height - 1 - edgeGuard;
        if (xEnd <= xStart || yEnd <= yStart) return PdfCropRect.Full;

        int rowThreshold = Math.Max(2, width / 160);
        int colThreshold = Math.Max(2, height / 160);
        const int inkDelta = 24;

        var rowCounts = new int[height];
        var colCounts = new int[width];

        for (int y = yStart; y <= yEnd; y++)
        {
            int rowOff = y * width * 4;
            int rCount = 0;
            for (int x = xStart; x <= xEnd; x++)
            {
                int off = rowOff + x * 4;
                int db = Math.Abs(bgra[off] - bgB);
                int dg = Math.Abs(bgra[off + 1] - bgG);
                int dr = Math.Abs(bgra[off + 2] - bgR);
                if (Math.Max(dr, Math.Max(dg, db)) > inkDelta)
                {
                    rCount++;
                    colCounts[x]++;
                }
            }
            rowCounts[y] = rCount;
        }

        int minY = -1, maxY = -1;
        for (int y = yStart; y <= yEnd; y++)
        {
            if (rowCounts[y] >= rowThreshold)
            {
                if (minY < 0) minY = y;
                maxY = y;
            }
        }
        int minX = -1, maxX = -1;
        for (int x = xStart; x <= xEnd; x++)
        {
            if (colCounts[x] >= colThreshold)
            {
                if (minX < 0) minX = x;
                maxX = x;
            }
        }
        if (minX < 0 || maxX < minX || minY < 0 || maxY < minY) return null;

        const double padX = 0.018;
        const double padY = 0.014;
        double x0 = Math.Max(0.0, (double)minX / width - padX);
        double x1 = Math.Min(1.0, (double)(maxX + 1) / width + padX);
        double y0 = Math.Max(0.0, (double)minY / height - padY);
        double y1 = Math.Min(1.0, (double)(maxY + 1) / height + padY);
        double cw = x1 - x0;
        double ch = y1 - y0;

        if (cw < 0.25 || ch < 0.18) return null;
        if (cw >= 0.97 && ch >= 0.97) return PdfCropRect.Full;
        return new PdfCropRect(x0, y0, cw, ch).ClampedMinimum();
    }

    public static int[] SampleIndices(int pageCount, int focusPage = 0, int limit = 12)
    {
        if (pageCount <= 0) return [];
        if (pageCount <= limit) return Enumerable.Range(0, pageCount).ToArray();
        var seen = new HashSet<int>();
        var picked = new List<int>(limit);
        void Add(int idx)
        {
            int c = Math.Clamp(idx, 0, pageCount - 1);
            if (seen.Add(c)) picked.Add(c);
        }
        Add(0);
        Add(focusPage);
        if (focusPage + 1 < pageCount) Add(focusPage + 1);
        if (focusPage > 0) Add(focusPage - 1);

        int interiorStart = pageCount >= 4 ? 1 : 0;
        int interiorSpan = Math.Max(1, pageCount - interiorStart);
        int slots = Math.Max(1, limit - picked.Count);
        for (int s = 0; s < slots && picked.Count < limit; s++)
        {
            int idx = interiorStart + (s * interiorSpan) / slots;
            Add(idx);
            if (picked.Count < limit && idx + 1 < pageCount) Add(idx + 1);
        }
        picked.Sort();
        return picked.Take(limit).ToArray();
    }

    public static PdfCropPlan BuildPlan(int pageCount, Dictionary<int, PdfCropRect?> sampled)
    {
        PdfCropRect? evenUnion = null;
        PdfCropRect? oddUnion = null;

        foreach (var (index, rect) in sampled)
        {
            if (rect is null || rect.IsFull) continue;
            if (index == 0 && pageCount >= 4) continue;
            if ((index & 1) == 0)
                evenUnion = evenUnion is null ? rect : evenUnion.Union(rect);
            else
                oddUnion = oddUnion is null ? rect : oddUnion.Union(rect);
        }

        var fallback = evenUnion ?? oddUnion ?? PdfCropRect.Full;
        var evenRef = (evenUnion ?? fallback).ClampedMinimum();
        var oddRef = (oddUnion ?? fallback).ClampedMinimum();

        var perPage = new Dictionary<int, PdfCropRect>();
        foreach (var (index, own) in sampled)
        {
            var reference = (index & 1) == 0 ? evenRef : oddRef;
            if (own is null)
                perPage[index] = reference;
            else if (own.IsFull)
                perPage[index] = PdfCropRect.Full;
            else
                perPage[index] = own.Union(reference).ClampedMinimum();
        }
        return new PdfCropPlan(evenRef, oddRef, perPage);
    }

    public static async Task<PdfCropRect?> DetectPageAsync(PdfDocument doc, int pageIndex, uint targetWidth = 240)
    {
        if (pageIndex < 0 || pageIndex >= (int)doc.PageCount) return PdfCropRect.Full;
        try
        {
            using var page = doc.GetPage((uint)pageIndex);
            if (page.Size.Width <= 1 || page.Size.Height <= 1) return PdfCropRect.Full;
            uint w = Math.Clamp(targetWidth, 32u, 320u);
            uint h = Math.Clamp((uint)Math.Round(w * page.Size.Height / page.Size.Width), 32u, 640u);
            using var stream = new InMemoryRandomAccessStream();
            await page.RenderToStreamAsync(stream, new PdfPageRenderOptions
            {
                DestinationWidth = w,
                DestinationHeight = h,
                BackgroundColor = Color.FromArgb(255, 255, 255, 255),
            });
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var pixelData = await decoder.GetPixelDataAsync(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Premultiplied,
                new BitmapTransform(),
                ExifOrientationMode.IgnoreExifOrientation,
                ColorManagementMode.DoNotColorManage);
            byte[] pixels = pixelData.DetachPixelData();
            return DetectBoundsBgra(pixels, (int)decoder.PixelWidth, (int)decoder.PixelHeight);
        }
        catch
        {
            return PdfCropRect.Full;
        }
    }

    public static async Task<PdfCropPlan> AnalyzeAsync(PdfDocument doc, int focusPage = 0)
    {
        int count = (int)doc.PageCount;
        if (count <= 0) return PdfCropPlan.Identity;
        var indices = SampleIndices(count, focusPage, 12);
        var sampled = new Dictionary<int, PdfCropRect?>(indices.Length);
        foreach (int idx in indices)
            sampled[idx] = await DetectPageAsync(doc, idx);
        return BuildPlan(count, sampled);
    }
}
