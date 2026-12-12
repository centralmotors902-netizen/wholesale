import type { Metadata } from 'next';
import './globals.css';
export const metadata: Metadata = { title: 'Cloth POS | Wholesale & Stitching', description: 'Simple cloth wholesale, tailor and sales management' };
export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) { return <html lang="en"><body>{children}</body></html>; }
